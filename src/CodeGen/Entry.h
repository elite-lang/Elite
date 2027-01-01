#pragma once

#include "Translater/SourcePackages.h"

namespace Elite::CodeGen {
struct Program {
    const IR::Module* root;
    std::vector<const IR::Module*> dependencies;
};

inline Program selectProgram(const std::filesystem::path& entry,
                             const Translater::IRTranslate::Modules& modules,
                             bool requireMain, bool checkSignature,
                             const std::filesystem::path& project) {
    namespace fs = std::filesystem;
    // Only files selected by the caller can provide the program entry.
    const bool directory = fs::is_directory(entry);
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
                if (checkSignature) {
                    auto result = dynamic_cast<const IR::IntegerType*>(&fn->function.signature.result);
                    if (!fn->parameters.empty() || !result || !result->isSigned || result->bits != 32)
                        throw std::invalid_argument("Expected func main() -> Int");
                }
                root = module;
                break;
            }
        }
    }
    if (!root && !requireMain) root = first;
    if (!root) throw std::invalid_argument("Missing main function");
    std::vector<const IR::Module*> dependencies;
    for (const auto& [name, module] : modules)
        if (module != root) dependencies.push_back(module);
    return {root, std::move(dependencies)};
}
}
