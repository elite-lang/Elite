#pragma once
#include "CallSafety.h"

namespace Elite::Translater::Safety {
using Declarations = std::map<Function, const IR::FunctionDecl*>;

// Shared IR projections. A CFG block marker does not re-evaluate its children.
Binding root(const IR::Expr&);
const IR::IRNode* evaluation(const IR::IRNode*);
void verifyResources(const IR::FunctionDecl&, const Results&, const Declarations&,
                     bool ownership, bool reads);
}
