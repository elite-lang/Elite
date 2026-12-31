#pragma once
#include "IR/IRBuilder.h"
#include <functional>

namespace Elite::Translater {
// Only a staged evaluation can request a missing formal. Ordinary eval
// still diagnoses attempts to read runtime storage immediately.
struct RequiredLocal : std::invalid_argument {
    RequiredLocal() : std::invalid_argument("compile-time evaluation cannot access runtime storage") {}
};
struct RequiredParameter : std::invalid_argument {
    const IR::ParameterSymbol& parameter;
    explicit RequiredParameter(const IR::ParameterSymbol& p)
        : std::invalid_argument("compile-time argument required for " + p.name +
                                ": cannot access runtime storage"), parameter(p) {}
};
using ResolveBody = std::function<const IR::FunctionDecl&(const IR::FunctionSymbol&)>;
const IR::ConstantExpr& foldScalar(IR::IRContext&, IR::Origin, const IR::ValueExpr&,
                                   const ResolveBody&, unsigned& budget, bool staged = false);
}
