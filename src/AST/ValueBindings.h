#pragma once
#include "EliteNodes.h"
#include <map>
#include <optional>

namespace Elite::AST {
// A missing expression masks a same-named outer constant with a runtime binding.
using ValueBindings = std::map<std::string, std::optional<Expr>>;

// Simultaneous substitution in expression slots. Declaration names, field
// selectors and named argument labels are never references to outer values.
inline NodeRef bindValues(const Registry& r, Syntax syntax, ValueBindings bindings, bool recordBody = false) {
    auto node = syntax.node();
    if (bindings.empty() || syntax.is<QuoteExpr>()) return node;
    if (syntax.is<Identifier>()) {
        auto found = bindings.find(syntax.as<Identifier>().name());
        if (found == bindings.end()) return node;
        if (!found->second) throw std::invalid_argument("Runtime binding: " + found->first);
        return found->second->node();
    }
    if (syntax.is<FunctionDecl>() || syntax.is<LambdaExpr>() || syntax.is<MacroDecl>()) {
        for (auto& param : node->get("parameters")) {
            auto p = Syntax(param.asChild());
            bindings.erase(p.is<Identifier>() ? p.as<Identifier>().name() : p.as<Parameter>().name().name());
        }
    }
    for (auto& field : node->schema().fields) {
        if (field.type != Type::Child || field.target == Identifier::kindName()) continue;
        if (syntax.is<ForEachStmt>() && field.name == "body")
            bindings.erase(syntax.as<ForEachStmt>().name().name());
        if (syntax.is<ComptimeFor>() && field.name == "body")
            bindings.erase(syntax.as<ComptimeFor>().name().name());
        auto slot = node->get(field.name);
        bool changed = false;
        for (auto& item : slot) {
            Syntax child(item.asChild());
            auto next = bindValues(r, child, bindings, syntax.is<StructDecl>());
            if (!recordBody && syntax.is<Block>() && (child.is<VarDecl>() || child.is<ConstDecl>()))
                bindings.erase(Identifier(child.node()->one("name").asChild()).name());
            if (next == child.node()) continue;
            item = Value(next);
            changed = true;
        }
        if (changed) node = r.replace(*node, field.name, std::move(slot));
    }
    return node;
}
}
