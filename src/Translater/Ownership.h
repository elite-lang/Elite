#pragma once
#include "IR/Statement.h"
#include <functional>
#include <set>

namespace Elite::Translater {
struct OwnershipError : std::invalid_argument {
    IR::Origin at;
    IR::Origin borrow;
    OwnershipError(const IR::Origin& origin, const std::string& reason)
        : std::invalid_argument("ownership: " + reason), at(origin) {}
};

// Symbols, not source spellings, identify storage across lexical scopes.
struct Ownership {
    std::set<const IR::VariableSymbol*> references;
    std::set<const IR::ValueExpr*> moves;
    std::set<const IR::ValueExpr*> implicitDrops;
    using Rule = std::function<int(const char*, int, int)>;
    void checkViews(const IR::IRNode&) const;
    void check(const IR::IRNode&, const Rule&) const;
    void verifyPointer(const IR::BlockStmt&, const IR::ParameterSymbol&) const;
};
}
