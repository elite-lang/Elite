#pragma once
#include "Type.h"

namespace Elite {
namespace IR {

enum class Visibility { Private, Internal, Public };
struct NamespaceSymbol;
struct SymbolScope {
    const NamespaceSymbol* space = nullptr;
    Visibility visibility = Visibility::Public;
    void check(IRContext&) const;
};

struct Symbol : IRNode {
    const std::string name;
    const Symbol* const owner;
    const SymbolScope lexical;
    Symbol(IRContext& c, Origin o, std::string n, const Symbol* parent = nullptr, SymbolScope scope = {})
        : IRNode(c, std::move(o)), name(std::move(n)), owner(parent), lexical(scope) {
        if (owner) c.check(*owner);
        lexical.check(c);
    }
};

struct ModuleSymbol : Symbol { using Symbol::Symbol; };
struct NamespaceSymbol : Symbol { using Symbol::Symbol; };
inline void SymbolScope::check(IRContext& c) const { if (space) c.check(*space); }
struct TypeSymbol : Symbol { using Symbol::Symbol; };
struct TypeParameterSymbol : TypeSymbol { using TypeSymbol::TypeSymbol; };
struct LabelSymbol : Symbol { using Symbol::Symbol; };

// An inferred lambda binds parameters before its result type is known.
struct LambdaScope final : Symbol { using Symbol::Symbol; };

struct FunctionSymbol final : Symbol {
    const FunctionType& signature;
    const Symbol& frame;
    const std::string builtin;
    FunctionSymbol(IRContext& c, Origin o, std::string n, const FunctionType& t,
                   const Symbol* parent = nullptr, const LambdaScope* scope = nullptr,
                   SymbolScope lexical = {}, std::string operation = {})
        : Symbol(c, std::move(o), std::move(n), parent, lexical), signature(t),
          frame(scope ? static_cast<const Symbol&>(*scope) : *this), builtin(std::move(operation)) {
        c.check(t);
        if (scope && scope->owner != parent) throw std::invalid_argument("Invalid lambda scope");
    }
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
