#pragma once
#include "IRBuilder.h"

namespace Elite::IR {
// Make a private definition with independent lexical and control-flow bindings.
const FunctionDecl& cloneFunction(IRContext&, const FunctionDecl&, const FunctionSymbol&);
const BlockExpr& inlineFunction(IRContext& ctx, IRBuilder&, const FunctionDecl&, const Symbol&, const Values&, const Values& captures, Origin);
}
