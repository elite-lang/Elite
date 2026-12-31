#pragma once
#include "Elite/ELP/Package.h"
#include "IRTranslate.h"
#include "Parser/Sdf.h"

namespace Elite::Translater {
// Each .e file owns a module. Keys are source paths relative to the import root.
IRTranslate::Modules compileSource(IR::IRContext&, const std::filesystem::path& entry,
                                   const Sdf::Grammar::Parser& parser, ELP::Package* output = nullptr);
}
