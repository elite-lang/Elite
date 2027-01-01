#include "Parser/EliteGrammar.h"
#include "IR/Schema.h"
#include "Translater/SourcePackages.h"
#ifdef ELITE_HAS_JIT
#include "Elite/CodeGen/CodeGen.h"
#include "Elite/JIT/JIT.h"
#include "stdlib_api.h"
#endif
#include "Translater/Diagnostic.h"
#include <algorithm>
#include <fstream>
#include <iostream>
#ifdef _WIN32
#include <io.h>
#else
#include <unistd.h>
#endif
#ifdef ELITE_LLC
#include <cstdlib>
#include <llvm/Support/Program.h>
#endif

using namespace Elite;
namespace fs = std::filesystem;

#ifdef ELITE_LLC
static void runTool(llvm::ArrayRef<llvm::StringRef> args) {
    std::string error;
    // A relocatable LLVM installation may be outside the system loader's path.
    std::optional<llvm::ArrayRef<llvm::StringRef>> env;
    std::vector<llvm::StringRef> entries;
    std::string searchPath = "LD_LIBRARY_PATH=" ELITE_LLVM_LIBDIR;
    if (args.front() == ELITE_LLC) {
        for (char** item = environ; *item; ++item) {
            llvm::StringRef value(*item);
            if (value.consume_front("LD_LIBRARY_PATH=")) {
                if (!value.empty()) searchPath += ":" + value.str();
            } else {
                entries.emplace_back(*item);
            }
        }
        entries.emplace_back(searchPath);
        env = entries;
    }
    int status = llvm::sys::ExecuteAndWait(args.front(), args, env, {}, 0, 0, &error);
    if (status != 0)
        throw std::runtime_error(args.front().str() + " failed (" + std::to_string(status) + ") " + error);
}

static void buildExecutable(const std::string& ir, const fs::path& output) {
    // Stage on the destination filesystem so a failed build preserves the old executable.
    auto pattern = (output.parent_path() / ".elite-XXXXXX").string();
    if (!mkdtemp(pattern.data()))
        throw std::system_error(errno, std::generic_category(), "Cannot stage executable");
    struct TempDirectory {
        fs::path path;
        ~TempDirectory() {
            std::error_code ignored;
            fs::remove_all(path, ignored);
        }
    } temp{pattern};
    const auto source = (temp.path / "program.ll").string();
    const auto object = (temp.path / "program.o").string();
    const auto binary = (temp.path / "program").string();
    std::ofstream file;
    file.exceptions(std::ios::failbit | std::ios::badbit);
    file.open(source);
    file << ir;
    file.close();
    runTool({ELITE_LLC, "-filetype=obj", "-relocation-model=pic", source, "-o", object});
    runTool({ELITE_CXX, object, "-Wl,--wrap=main", ELITE_RUNTIME, "-o", binary});
    fs::rename(binary, output);
}
#endif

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

int main(int argc, char* argv[]) {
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
    const bool build = argc >= 2 && std::string_view(argv[1]) == "--build";
    const bool lib = argc >= 2 && std::string_view(argv[1]) == "--lib";
    std::string mode = argc == 2 && !build && !lib ? "--check" : argc >= 2 ? argv[1] : "";
    const char* path = argv[argc - 1];
    const char* output = "a.out";
    bool valid = argc == 2 || argc == 3 || load;
    if (build || lib) {
        valid = argc == 3;
        if (argc == 5 && std::string_view(argv[3]) == "-o") {
            path = argv[2];
            output = argv[4];
            valid = true;
        } else if (argc == 5 && std::string_view(argv[2]) == "-o") {
            output = argv[3];
            valid = true;
        }
    }
    if (!valid || ((build || lib) && !*output) || (!build && !lib && mode != "--inspect" && mode != "--run" && mode != "--check" &&
                   mode != "--emit-ir" && mode != "--emit-llvm" && mode != "--emit-c-header")) {
        std::cerr << "Usage: elite [--diagnostics=pretty|plain] [--check|--run [--load library]|--emit-ir|--emit-llvm|--emit-c-header] <input>\n"
                     "       elite --run [--load library] <input> -- [args...]\n"
                     "       elite --build <package-directory|file.e> [-o executable]\n"
                     "       elite --lib <package-directory|file.e> [-o package.elp]\n"
                     "       elite --inspect <package.elp>\n";
        return 2;
    }
#ifndef ELITE_LLC
    if (build) {
        std::cerr << "--build requires a native Linux build with -DELITE_BUILD_CODEGEN=ON and LLVM 23 llc\n";
        return 2;
    }
#endif
#ifndef ELITE_HAS_JIT
    if (!lib && mode != "--inspect" && mode != "--emit-ir" && mode != "--check") {
        std::cerr << "Rebuild with -DELITE_BUILD_CODEGEN=ON to enable LLVM and JIT\n";
        return 2;
    }
#endif
    try {
        IR::IRContext context;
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
        if (lib) {
            auto destination = argc == 3 ? fs::path(entry.stem().string() + ".elp") : fs::path(output);
            if (destination.extension() != ".elp") throw std::invalid_argument("Expected .elp output");
            ELP::Package package;
            Translater::compileSource(context, entry, parser, &package);
            package.save(destination);
            return 0;
        }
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
        // Only files selected by the caller can provide the program entry.
        const bool directory = fs::is_directory(entry);
        const auto project = Translater::importRoot(entry);
        const IR::Module* first = nullptr;
        const IR::Module* root = nullptr;
        for (const auto& [name, module] : modules) {
            auto unit = project / name;
            if ((directory ? unit.parent_path() : unit) != entry) continue;
            if (!first) first = module;
            for (auto* decl : module->members) {
                auto* fn = dynamic_cast<const IR::FunctionDecl*>(decl);
                if (fn && fn->body && fn->function.name == "main") {
                    if (root) throw std::invalid_argument("Multiple main functions in entry directory");
                    if (build) {
                        auto result = dynamic_cast<const IR::IntegerType*>(&fn->function.signature.result);
                        if (!fn->parameters.empty() || !result || !result->isSigned || result->bits != 32)
                            throw std::invalid_argument("Expected func main() -> Int");
                    }
                    root = module;
                    break;
                }
            }
        }
        if (!root && !build && mode != "--run") root = first;
        if (!root) throw std::invalid_argument("Missing main function");
        if (mode == "--emit-c-header") {
            if (directory) throw std::invalid_argument("Select a single .e file for C header export");
            std::cout << CodeGen::emitCHeader(*root);
            return 0;
        }
        std::vector<const IR::Module*> dependencies;
        for (const auto& [name, module] : modules)
            if (module != root) dependencies.push_back(module);
        if (mode == "--emit-llvm") {
            std::cout << CodeGen::emitIR(*root, dependencies);
            return 0;
        }
#ifdef ELITE_LLC
        if (build) {
            auto destination = fs::absolute(output);
            if (destination.extension() == ".e" || (fs::exists(destination) &&
                (!fs::is_regular_file(destination) || fs::equivalent(entry, destination))))
                throw std::invalid_argument("Invalid executable output path");
            buildExecutable(CodeGen::emitIR(*root, dependencies), destination);
            return 0;
        }
#endif
        const auto library = load ? fs::canonical(argv[3]).string() : std::string{};
        JIT::Engine engine(*root, dependencies, library);
        return engine.run();
#endif
    } catch (const Translater::LocatedError& e) {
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
    } catch (const std::exception& e) {
        std::cerr << path << ": " << e.what() << '\n';
        return 1;
    }
}
