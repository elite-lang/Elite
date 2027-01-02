#pragma once
#include "IRTranslate.h"

namespace Elite::Translater {
// Propagate a call-site type constant into a shared generic body. The shared
// function remains one machine-code entry for unknown T, bound values and
// separate compilation. Specialized clones use private names.
void specializeKnownGenerics(IR::IRContext&, IRTranslate::Modules&);
}
