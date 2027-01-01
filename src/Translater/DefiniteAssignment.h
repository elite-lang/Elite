#pragma once
#include "Elite/Translater/PassManager.h"

namespace Elite::Translater {
// Interpreter-only functions are absent from the emitted module.
void checkInterpretedBody(const IR::FunctionDecl&);
void checkFunctionFlow(ModuleAnalyses&);
}
