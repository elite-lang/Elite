#pragma once
#include "Elite/ELP/Package.h"
#include "IRTranslate.h"
#include "Parser/Sdf.h"

namespace Elite::Translater {
// Canonical entry path to the nearest marked project, or the legacy package parent.
std::filesystem::path importRoot(const std::filesystem::path& entry);

// Callbacks are borrowed for one synchronous translation. No AST crosses the ABI.
struct SourceLoader {
    std::filesystem::path root;
    IRTranslate::VisitUnit visit;
    std::function<std::string(const std::filesystem::path&)> read;
    std::function<std::vector<std::filesystem::path>(const std::filesystem::path&, const char*)> files;
    std::function<std::string(const std::filesystem::path&, const std::filesystem::path&, const std::string&)> locate;
};

// Each .e file owns a module. Keys are source paths relative to the import root.
IRTranslate::Modules compileSource(IR::IRContext&, const std::filesystem::path& entry,
                                   const Sdf::Grammar::Parser& parser, ELP::Package* output = nullptr,
                                   const SourceLoader* loader = nullptr);
}
