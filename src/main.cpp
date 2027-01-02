#include "Parser/EliteGrammar.h"
#include "IR/Schema.h"
#include "Translater/SourcePackages.h"
#include "Build/CompileSession.h"
#ifdef ELITE_HAS_JIT
#include "Elite/CodeGen/CodeGen.h"
#include "CodeGen/Entry.h"
#include "CodeGen/CrossTarget.h"
#include "Elite/JIT/JIT.h"
#include "stdlib_api.h"
#endif
#include "Translater/Diagnostic.h"
#include <algorithm>
#include <chrono>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string_view>
#include <thread>
#ifdef _WIN32
#include <io.h>
#else
#include <unistd.h>
#endif
using namespace Elite;
namespace fs = std::filesystem;

static bool terminalDiagnostics() {
#ifdef _WIN32
    return _isatty(_fileno(stderr));
#else
    return isatty(STDERR_FILENO);
#endif
}

static void printLocation(const fs::path& file, AST::SourceRange at, const char* level,
                          const std::string& message, bool embedded) {
    std::cerr << file.string() << ':' << at.line << ':' << at.column
              << ": " << level << ": " << message << '\n';
    // ELP and built-in units need not have source text on disk.
    if (embedded || !at.line || !at.column) return;
    std::ifstream source(file, std::ios::binary);
    std::string line;
    for (unsigned i = 0; i < at.line; ++i) {
        line.clear();
        if (!std::getline(source, line) && !(source.eof() && i + 1 == at.line)) return;
    }
    if (!line.empty() && line.back() == '\r') line.pop_back();
    size_t start = at.column - 1;
    if (start > line.size()) return;
    auto width = at.end > at.begin ? at.end - at.begin : 1;
    auto end = start + std::min(width, line.size() - start);
    // Columns are byte-based. Keep tabs aligned with the source gutter and
    // avoid printing terminal control sequences from the input.
    for (char& c : line)
        if ((static_cast<unsigned char>(c) < 32 && c != '\t') || c == 127) c = ' ';
    auto number = std::to_string(at.line);
    std::cerr << number << " | " << line << '\n' << std::string(number.size(), ' ') << " | ";
    for (size_t i = 0; i < start; ++i) {
        if ((line[i] & 0xc0) != 0x80) std::cerr << (line[i] == '\t' ? '\t' : ' ');
    }
    std::cerr << '^';
    for (size_t i = start + 1; i < end; ++i)
        if ((line[i] & 0xc0) != 0x80) std::cerr << (line[i] == '\t' ? '\t' : '~');
    std::cerr << '\n';
}

static int reportError(const char* path, bool pretty, const std::exception& error) {
    if (auto* located = dynamic_cast<const Translater::LocatedError*>(&error)) {
        const auto& e = *located;
        if ((pretty || !e.expansion.empty()) && !e.unit.empty() && e.range.line) {
            auto& unit = e.sourceUnit.empty() ? e.unit : e.sourceUnit;
            bool embedded = unit.starts_with('@');
            auto file = embedded ? fs::path(unit) : Translater::importRoot(fs::canonical(path)) / unit;
            if (!pretty) {
                std::cerr << file.string() << ":" << e.range.line << ":" << e.range.column << ": " << e.reason << '\n';
                return 1;
            }
            printLocation(file, e.range, "error", e.reason, embedded);
            if (e.related.line) printLocation(file, e.related, "note", e.note, embedded);
            for (const auto& detail : e.details) std::cerr << "note: " << detail << '\n';
            for (size_t i = 0; i < e.expansion.size(); ++i) {
                if (e.omitted && i + 1 == e.expansion.size())
                    std::cerr << "note: " << e.omitted << " expansion frames omitted\n";
                std::cerr << e.expansion[i] << '\n';
            }
        } else if (e.nodeId && !e.unit.empty()) {
            auto file = Translater::importRoot(fs::canonical(path)) / e.unit;
            std::cerr << (file == fs::canonical(path) ? std::string(path) : file.string())
                      << ": " << e.range.line << ":" << e.range.column << ": " << e.reason << '\n';
        } else std::cerr << path << ": " << e.what() << '\n';
        return 1;
    }
    std::cerr << path << ": " << error.what() << '\n';
    return 1;
}

static void usage() {
    std::cerr << "Usage: elite [--diagnostics=pretty|plain] [--check|--run [--load library]|--emit-ir|--emit-llvm [-O[0-3]]|--emit-c-header] <input>\n"
                 "       elite [-O[0-3]] --run [--load library] <input> -- [args...]\n"
                 "       elite [-O|-O0|-O1|-O2|-O3] --build <package-directory|file.e> [-o executable] [--cache directory] [--rebuild]\n"
                 "       elite --lib <package-directory|file.e> [-o package.elp]\n"
                 "       elite --inspect <package.elp>\n"
                 "       elite --serve [--cache directory] [project]\n"
                 "       elite --watch <package-directory|file.e> [-o executable] [--cache directory]\n";
}

int main(int argc, char* argv[]) {
    int level = -1;
    int kept = 1;
    for (int i = 1; i < argc; ++i) {
        std::string_view arg(argv[i]);
        if (arg == "--") {
            while (i < argc) argv[kept++] = argv[i++];
            break;
        }
        if (arg.starts_with("-O")) {
            if (arg == "-O") level = 1;
            else if (arg.size() == 3 && arg[2] >= '0' && arg[2] <= '3') level = arg[2] - '0';
            else {
                std::cerr << "Expected -O or -O0 through -O3\n";
                return 2;
            }
        } else {
            argv[kept++] = argv[i];
            if ((arg == "-o" || arg == "--load" || arg == "--cache") && i + 1 < argc)
                argv[kept++] = argv[++i];
        }
    }
    argc = kept;
    argv[argc] = nullptr;
    bool pretty = terminalDiagnostics();
    if (argc > 1 && std::string_view(argv[1]).starts_with("--diagnostics=")) {
        auto option = std::string_view(argv[1]);
        if (option != "--diagnostics=pretty" && option != "--diagnostics=plain") {
            std::cerr << "Expected --diagnostics=pretty or --diagnostics=plain\n";
            return 1;
        }
        pretty = option == "--diagnostics=pretty";
        ++argv;
        --argc;
    }
    if (argc >= 4 && std::string_view(argv[1]) == "--run") {
        int separator = std::string_view(argv[2]) == "--load" ? 5 : 3;
        if (argc > separator && std::string_view(argv[separator]) == "--") {
#ifdef ELITE_HAS_JIT
            elite_set_args(argc - separator - 1, argv + separator + 1);
#endif
            argc = separator;
        }
    }

    const bool load = argc == 5 && std::string_view(argv[1]) == "--run" &&
                      std::string_view(argv[2]) == "--load";
    std::string mode = argc >= 2 ? argv[1] : "";
    if (argc == 2 && mode[0] != '-') mode = "--check";
    const char* path = argc >= 2 ? argv[argc - 1] : "";
    const char* output = "a.out";
    fs::path cache;
    bool rebuild = false;
    bool valid = false;

    auto takeOption = [&](int& i, std::string_view arg) {
        if (arg == "--rebuild") {
            rebuild = true;
            return true;
        }
        if (arg == "-o" && i + 1 < argc) {
            output = argv[++i];
            return true;
        }
        if (arg == "--cache" && i + 1 < argc) {
            cache = argv[++i];
            return true;
        }
        return false;
    };

    if (load) {
        valid = true;
        path = argv[4];
    } else if (mode == "--build" || mode == "--lib" || mode == "--watch") {
        const char* input = nullptr;
        valid = true;
        for (int i = 2; i < argc; ++i) {
            std::string_view arg = argv[i];
            if (takeOption(i, arg)) continue;
            if (!input && arg[0] != '-') input = argv[i];
            else valid = false;
        }
        if (!input || !*output) valid = false;
        else path = input;
        if (mode == "--lib" && (cache != fs::path{} || rebuild)) valid = false;
    } else if (mode == "--serve") {
        valid = true;
        const char* project = nullptr;
        for (int i = 2; i < argc; ++i) {
            std::string_view arg = argv[i];
            if (takeOption(i, arg)) continue;
            if (!project && arg[0] != '-') project = argv[i];
            else valid = false;
        }
        path = project ? project : ".";
    } else if (argc == 2 || argc == 3) {
        valid = true;
        if (argc == 3) path = argv[2];
        else path = argv[1];
    }

    if (level >= 0 && mode != "--build" && mode != "--watch" && mode != "--serve" &&
        mode != "--run" && mode != "--emit-llvm")
        valid = false;
    if (!valid || (mode != "--inspect" && mode != "--run" && mode != "--check" &&
                   mode != "--emit-ir" && mode != "--emit-llvm" && mode != "--emit-c-header" &&
                   mode != "--build" && mode != "--lib" && mode != "--serve" && mode != "--watch")) {
        usage();
        return 2;
    }
#ifndef ELITE_LLC
    if (mode == "--build" || mode == "--watch") {
        std::cerr << mode << " requires a native Linux build with -DELITE_BUILD_CODEGEN=ON and LLVM 23 llc\n";
        return 2;
    }
#endif
#ifndef ELITE_HAS_JIT
    if (mode != "--lib" && mode != "--inspect" && mode != "--emit-ir" && mode != "--check" && mode != "--serve") {
        std::cerr << "Rebuild with -DELITE_BUILD_CODEGEN=ON to enable LLVM and JIT\n";
        return 2;
    }
#endif
    try {
#ifdef ELITE_HAS_JIT
        EliteTarget::configure();
        if (EliteTarget::triple() && mode == "--run") throw std::invalid_argument("Cross targets cannot run in the host JIT");
#endif
        if (mode == "--serve") {
            Build::CompileSession session(cache, rebuild, level);
            std::cerr << "elite serve ready\n";
            std::string line;
            while (std::getline(std::cin, line)) {
                if (line.empty()) continue;
                auto trim = [](std::string text) {
                    auto first = text.find_first_not_of(" \t");
                    if (first == std::string::npos) return std::string{};
                    auto last = text.find_last_not_of(" \t");
                    return text.substr(first, last - first + 1);
                };
                auto split = line.find_first_of(" \t");
                std::string command = split == std::string::npos ? line : line.substr(0, split);
                std::string rest = split == std::string::npos ? std::string{} : trim(line.substr(split));
                std::string input, destination;
                try {
                    if (command == "quit" || command == "exit") {
                        std::cout << "ok\n" << std::flush;
                        return 0;
                    }
                    if (command == "status") {
                        std::cout << "ok " << session.status() << '\n' << std::flush;
                        continue;
                    }
                    if (command == "invalidate") {
                        session.invalidate();
                        std::cout << "ok\n" << std::flush;
                        continue;
                    }
                    if (command == "check") {
                        input = rest;
                        if (input.empty()) throw std::invalid_argument("Expected check <input>");
                        bool hit = false;
                        session.check(input, &hit);
                        std::cout << (hit ? "ok cached\n" : "ok\n") << std::flush;
                        continue;
                    }
#ifdef ELITE_LLC
                    if (command == "build") {
                        auto flag = rest.rfind(" -o ");
                        if (flag != std::string::npos) {
                            input = trim(rest.substr(0, flag));
                            destination = trim(rest.substr(flag + 4));
                        } else {
                            input = rest;
                            destination = "a.out";
                        }
                        if (input.empty()) throw std::invalid_argument("Expected build <input> [-o output]");
                        bool hit = false;
                        if (session.build(input, destination, &hit))
                            throw std::runtime_error("Native build failed");
                        std::cout << (hit ? "ok cached " : "ok ") << destination << '\n' << std::flush;
                        continue;
                    }
#endif
                    throw std::invalid_argument("Unknown command");
                } catch (const std::exception& error) {
                    reportError(input.empty() ? path : input.c_str(), pretty, error);
                    std::cout << "error\n" << std::flush;
                }
            }
            return 0;
        }

        auto entry = fs::canonical(path);
        if (mode == "--inspect") {
            auto package = ELP::Package::open(entry);
            std::cout << "ELP v" << package.version() << '\n';
            for (const auto& [name, record] : package.records())
                std::cout << name << " v" << record.version << (record.required ? " required " : " optional ")
                          << record.bytes.size() << " bytes\n";
            return 0;
        }
        auto parser = Sdf::eliteParser();
        if (mode == "--lib") {
            IR::IRContext context;
            auto destination = std::string_view(output) == "a.out"
                ? fs::path(entry.stem().string() + ".elp") : fs::path(output);
            if (destination.extension() != ".elp") throw std::invalid_argument("Expected .elp output");
            ELP::Package package;
            Translater::compileSource(context, entry, parser, &package);
            package.save(destination);
            return 0;
        }
#ifdef ELITE_LLC
        if (mode == "--build" || mode == "--watch") {
            Build::CompileSession session(cache, rebuild, level);
            auto destination = fs::absolute(output);
            if (destination.extension() == ".e" || (fs::exists(destination) &&
                (!fs::is_regular_file(destination) || fs::equivalent(entry, destination))))
                throw std::invalid_argument("Invalid executable output path");
            if (mode == "--build")
                return session.build(entry, destination);
            std::cerr << "watching " << entry.string() << '\n';
            std::string last;
            for (;;) {
                try {
                    auto snap = session.snapshot(entry);
                    if (snap.fingerprint != last) {
                        if (session.build(entry, destination))
                            throw std::runtime_error("Native build failed");
                        last = snap.fingerprint;
                        std::cerr << "rebuilt " << destination.string() << '\n';
                    }
                } catch (const std::exception& error) {
                    reportError(path, pretty, error);
                    last.clear();
                }
                std::this_thread::sleep_for(std::chrono::milliseconds(250));
            }
        }
#endif
        IR::IRContext context;
        auto modules = Translater::compileSource(context, entry, parser);
        if (mode == "--emit-ir") {
            std::vector<const IR::Module*> graph;
            for (const auto& [name, module] : modules) graph.push_back(module);
            std::cout << IR::printModules(graph);
            return 0;
        }
        if (mode == "--check") {
            for (const auto& [name, module] : modules)
                std::cout << name << ": " << module->members.size() << " IR declarations\n";
            return 0;
        }
#ifdef ELITE_HAS_JIT
        auto [root, dependencies] = CodeGen::selectProgram(entry, modules, mode == "--run", false,
                                                           Translater::importRoot(entry));
        if (mode == "--emit-c-header") {
            if (fs::is_directory(entry)) throw std::invalid_argument("Select a single .e file for C header export");
            std::cout << CodeGen::emitCHeader(*root);
            return 0;
        }
        if (mode == "--emit-llvm") {
            std::cout << CodeGen::emitIR(*root, dependencies, std::max(level, 0));
            return 0;
        }
        const auto library = load ? fs::canonical(argv[3]).string() : std::string{};
        JIT::Engine engine(*root, dependencies, library, std::max(level, 0));
        return engine.run();
#endif
    } catch (const std::exception& e) {
        return reportError(path, pretty, e);
    }
    return 0;
}
