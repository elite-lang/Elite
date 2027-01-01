#pragma once
#include "Statement.h"

namespace Elite {
namespace IR {

struct Declaration : IRNode {
    const Symbol& symbol;
    Declaration(IRContext& c, Origin o, const Symbol& s)
        : IRNode(c, std::move(o)), symbol(s) { c.check(s); }
};
using Declarations = std::vector<const Declaration*>;
using Parameters = std::vector<const ParameterSymbol*>;

struct FunctionDecl final : Declaration {
    const FunctionSymbol& function;
    const Parameters parameters;
    const BlockStmt* const body; // External declarations need no local body.
    const bool isPublic;
    const Parameters captures; // Hidden, read-only environment bindings in capture order.
    FunctionDecl(IRContext& c, Origin o, const FunctionSymbol& f, Parameters p,
                 const BlockStmt* b = nullptr, bool visible = true, Parameters env = {})
        : Declaration(c, std::move(o), f), function(f), parameters(std::move(p)), body(b), isPublic(visible),
          captures(std::move(env)) {
        for (auto capture : captures) {
            if (!capture || capture->owner != &f.frame || capture->writable || !b)
                throw std::invalid_argument("Invalid closure binding");
            c.check(*capture);
        }
        if (b) c.check(*b);
        const auto& types = f.signature.parameters;
        if (types.size() != parameters.size()) throw std::invalid_argument("Parameter count");
        for (std::size_t i = 0; i < types.size(); ++i) {
            auto param = parameters[i];
            if (!param || param->owner != &f.frame || &param->type != types[i])
                throw std::invalid_argument("Invalid function parameter");
        }
    }
};

struct EnumDecl final : Declaration {
    const EnumType& type;
    EnumDecl(IRContext& c, Origin o, const EnumType& t)
        : Declaration(c, std::move(o), t.symbol), type(t) { c.check(t); }
};

struct StructDecl final : Declaration {
    const TypeSymbol& record;
    const bool isUnion;
    // Compile-time specialization metadata, independent of the storage layout.
    const Types typeArguments;
    const std::vector<const FieldSymbol*> fields;
    const FieldSymbol& field(const std::string& name) const {
        for (auto f : fields)
            if (f->name == name) return *f;
        throw std::invalid_argument("Unknown field: " + record.name + "." + name);
    }
    StructDecl(IRContext& c, Origin o, const TypeSymbol& s, std::vector<const FieldSymbol*> fs, bool overlap = false, Types args = {})
        : Declaration(c, std::move(o), s), record(s), isUnion(overlap), typeArguments(std::move(args)), fields(std::move(fs)) {
        for (auto f : fields)
            if (!f || f->owner != &s) throw std::invalid_argument("Wrong field owner");
    }
};

struct Module final : Declaration {
    const Declarations members;
    Module(IRContext& c, Origin o, const ModuleSymbol& s, Declarations ds)
        : Declaration(c, std::move(o), s), members(std::move(ds)) {
        for (auto d : members)
            if (!d || d->symbol.owner != &s) throw std::invalid_argument("Wrong module owner");
    }
};

}
}
