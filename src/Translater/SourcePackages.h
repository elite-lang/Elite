#pragma once
#include "IRTranslate.h"
#include "Parser/Sdf.h"

namespace Elite::Translater {
// Resolve a.b to <root>/a/b/. Keep one immutable grammar per loader.
IRTranslate::Loader sourcePackages(std::filesystem::path root, Sdf::Grammar::Parser parser);
IRTranslate::Modules compileDirectory(IR::IRContext&, const std::filesystem::path& entry,
                                      const Sdf::Grammar::Parser& parser);
}
