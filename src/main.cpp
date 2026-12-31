#include "Parser/EliteGrammar.h"
#include "Translater/SourcePackages.h"
#ifdef ELITE_HAS_JIT
#include "Elite/CodeGen/CodeGen.h"
#include "Elite/JIT/JIT.h"
#endif
#include <iostream>

using namespace Elite;
namespace fs = std::filesystem;

int main(int argc, char* argv[]) {
    const bool load = argc == 5 && std::string_view(argv[1]) == "--run" &&
                      std::string_view(argv[2]) == "--load";
    std::string mode = argc == 3 || load ? argv[1] : "--check";
    if ((argc != 2 && argc != 3 && !load) ||
        (mode != "--run" && mode != "--check" && mode != "--emit-llvm" && mode != "--emit-c-header")) {
        std::cerr << "Usage: elite [--check|--run [--load library]|--emit-llvm|--emit-c-header] <package-directory|file.e>\n";
        return 2;
    }
#ifndef ELITE_HAS_JIT
    if (mode != "--check") {
        std::cerr << "Rebuild with -DELITE_BUILD_CODEGEN=ON to enable LLVM and JIT\n";
        return 2;
    }
#endif
    const auto* path = argv[argc - 1];
    try {
        IR::IRContext context;
        auto entry = fs::canonical(path);
        auto parser = Sdf::eliteParser();
        auto modules = Translater::compileSource(context, entry, parser);
        if (mode == "--check") {
            for (const auto& [name, module] : modules)
                std::cout << name << ": " << module->members.size() << " IR declarations\n";
            return 0;
        }
#ifdef ELITE_HAS_JIT
        // Only files selected by the caller can provide the program entry.
        const bool directory = fs::is_directory(entry);
        const IR::Module* first = nullptr;
        const IR::Module* root = nullptr;
        for (const auto& [name, module] : modules) {
            fs::path unit(name);
            if (directory ? unit.parent_path() != entry.filename()
                          : unit != entry.parent_path().filename() / entry.filename()) continue;
            if (!first) first = module;
            for (auto* decl : module->members) {
                auto* fn = dynamic_cast<const IR::FunctionDecl*>(decl);
                if (fn && fn->body && fn->function.name == "main") {
                    if (root) throw std::invalid_argument("Multiple main functions in entry directory");
                    root = module;
                    break;
                }
            }
        }
        if (!root && mode != "--run") root = first;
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
        const auto library = load ? fs::canonical(argv[3]).string() : std::string{};
        JIT::Engine engine(*root, dependencies, library);
        return engine.run();
#endif
    } catch (const std::exception& e) {
        std::cerr << path << ": " << e.what() << '\n';
        return 1;
    }
}
