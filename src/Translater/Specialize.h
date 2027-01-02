#pragma once
#include "IRTranslate.h"

namespace Elite::Translater {
// Materialize a descriptor-only ELP target in the consuming module.
const IR::FunctionDecl& specializeIRTarget(IR::IRContext&, const IR::FunctionDecl&, const IR::Type&,
                                         const IR::ModuleSymbol&, unsigned& serial);

// Propagate a call-site type constant into a shared generic body. The shared
// function remains one machine-code entry for unknown T, bound values and
// separate compilation. Specialized clones use private names.
void specializeKnownGenerics(IR::IRContext&, IRTranslate::Modules&);
}
