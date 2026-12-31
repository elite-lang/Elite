#pragma once
#include "IR/IRBuilder.h"
#include <functional>

namespace Elite::Translater {
using ResolveBody = std::function<const IR::FunctionDecl&(const IR::FunctionSymbol&)>;
const IR::ConstantExpr& foldScalar(IR::IRContext&, IR::Origin, const IR::ValueExpr&,
                                   const ResolveBody&, unsigned& budget);
}
