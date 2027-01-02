#pragma once
#include "EliteNodes.h"

namespace Elite::AST {
// A dotted path has no calls, indexing or computed receiver.
inline std::string expressionPath(Expr e) {
    if (e.is<Identifier>()) return e.as<Identifier>().name();
    if (!e.is<MemberExpr>()) return {};
    auto member = e.as<MemberExpr>();
    auto prefix = expressionPath(member.object());
    return prefix.empty() ? "" : prefix + "." + member.member().name();
}

// Reinterpret expression syntax in a type-argument position, including
// nested applications and the integer literals accepted by TypeArg.
inline TypeExpr typeSyntax(const Registry& r, Expr e) {
    if (e.is<TypeLiteral>()) return e.as<TypeLiteral>().type();
    const auto site = e.node()->source;
    auto path = e.is<IntLiteral>() ? std::to_string(e.as<IntLiteral>().value())
        : expressionPath(e.is<CallExpr>() ? e.as<CallExpr>().callee() : e);
    if (path.empty()) return ValueArgument(r.make(ValueArgument::kindName(), {{Value(e.node())}}, site));
    if (!e.is<CallExpr>())
        return NamedType(r.make(NamedType::kindName(), {{Value(path)}}, site));
    Slot args;
    for (auto arg : e.as<CallExpr>().arguments()) args.emplace_back(typeSyntax(r, arg).node());
    return ApplyType(r.make(ApplyType::kindName(), {{Value(path)}, std::move(args)}, site));
}
}
