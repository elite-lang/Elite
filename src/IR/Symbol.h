#pragma once
#include "Type.h"

namespace Elite {
namespace IR {

struct Symbol : IRNode {
    const std::string name;
    const Symbol* const owner;
    Symbol(IRContext& c, Origin o, std::string n, const Symbol* parent = nullptr)
        : IRNode(c, std::move(o)), name(std::move(n)), owner(parent) {
        if (owner) c.check(*owner);
    }
};

struct ModuleSymbol : Symbol { using Symbol::Symbol; };
struct NamespaceSymbol : Symbol { using Symbol::Symbol; };
struct TypeSymbol : Symbol { using Symbol::Symbol; };
struct TypeParameterSymbol : TypeSymbol { using TypeSymbol::TypeSymbol; };
struct LabelSymbol : Symbol { using Symbol::Symbol; };

struct FunctionSymbol final : Symbol {
    const FunctionType& signature;
    FunctionSymbol(IRContext& c, Origin o, std::string n, const FunctionType& t,
                   const Symbol* parent = nullptr)
        : Symbol(c, std::move(o), std::move(n), parent), signature(t) { c.check(t); }
};

struct VariableSymbol : Symbol {
    const Type& type;
    const bool writable;
    VariableSymbol(IRContext& c, Origin o, std::string n, const Type& t,
                   bool mut = false, const Symbol* parent = nullptr)
        : Symbol(c, std::move(o), std::move(n), parent), type(t), writable(mut) { c.check(t); }
};
struct LocalSymbol final : VariableSymbol { using VariableSymbol::VariableSymbol; };
struct GlobalSymbol final : VariableSymbol { using VariableSymbol::VariableSymbol; };
struct ParameterSymbol final : VariableSymbol { using VariableSymbol::VariableSymbol; };
struct FieldSymbol final : VariableSymbol { using VariableSymbol::VariableSymbol; };

}
}
