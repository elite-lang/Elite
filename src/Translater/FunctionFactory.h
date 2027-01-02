#pragma once
#include "SyntaxEditor.h"
#include <map>

namespace Elite::Translater {
// A file-level factory application creates a fresh generic declaration.
// Captures become private, unspellable constants, so a caller's locals
// cannot affect the predicate or the generated specialization.
inline std::vector<A::Decl> expandFunctionFactories(const std::vector<A::Decl>& input) {
    std::map<std::string, A::FunctionDecl> factories;
    auto isFactory = [](A::FunctionDecl fn) {
        if (!fn.result().is<A::NamedType>() || fn.result().as<A::NamedType>().name() != "Function") return false;
        if (!fn.body()) return false;
        auto statements = fn.body().value().statements();
        if (statements.empty() || !statements.front().is<A::FunctionDecl>()) return false;
        for (auto m : fn.modifiers()) if (m.name() == "comptime") return true;
        return false;
    };
    for (auto d : input) {
        if (!d.is<A::FunctionDecl>()) continue;
        auto fn = d.as<A::FunctionDecl>();
        if (!isFactory(fn)) continue;
        auto body = fn.body() ? fn.body().value().statements() : std::vector<A::Stmt>{};
        if (body.size() != 2 || !body[0].is<A::FunctionDecl>() || !body[1].is<A::ReturnStmt>())
            throw std::invalid_argument("Expected a nested function and its return in a Function factory");
        auto value = body[1].as<A::ReturnStmt>().value();
        if (!value || !value.value().is<A::Identifier>() ||
            value.value().as<A::Identifier>().name() != body[0].as<A::FunctionDecl>().name().name())
            throw std::invalid_argument("Expected the nested function as factory result");
        if (!factories.emplace(fn.name().name(), fn).second)
            throw std::invalid_argument("Duplicate Function factory");
    }
    if (factories.empty()) return input;
    std::vector<A::Decl> result;
    for (auto d : input) {
        if (d.is<A::FunctionDecl>() && isFactory(d.as<A::FunctionDecl>())) continue;
        if (!d.is<A::VarDecl>() || !d.as<A::VarDecl>().initializer() ||
            !d.as<A::VarDecl>().initializer().value().is<A::CallExpr>()) {
            result.push_back(d);
            continue;
        }
        auto binding = d.as<A::VarDecl>();
        auto call = binding.initializer().value().as<A::CallExpr>();
        auto it = call.callee().is<A::Identifier>() ? factories.find(call.callee().as<A::Identifier>().name()) : factories.end();
        if (it == factories.end()) { result.push_back(d); continue; }
        auto params = it->second.parameters();
        auto args = call.arguments();
        if (params.size() != args.size()) throw std::invalid_argument("Wrong Function factory argument count");
        auto nested = it->second.body().value().statements().front().as<A::FunctionDecl>();
        SyntaxEditor edit;
        const auto& registry = edit.registry();
        std::map<std::string, std::string> captures;
        for (size_t i = 0; i < params.size(); ++i) {
            auto key = params[i].name().name();
            auto hidden = "$capture$" + binding.name().name() + "$" + key;
            if (!captures.emplace(key, hidden).second) throw std::invalid_argument("Duplicate factory parameter");
            auto name = A::Identifier(registry, hidden);
            auto annotation = A::TypeExpr(edit.adopt(params[i].type().node()));
            result.emplace_back(A::ConstDecl(registry, name, annotation, A::Expr(edit.adopt(args[i].node()))));
        }
        for (auto param : nested.parameters()) captures.erase(param.name().name());
        captures[nested.name().name()] = binding.name().name();
        edit.rewrite = [&](A::Syntax n) -> A::NodeRef {
            if (n.is<A::Identifier>()) {
                auto found = captures.find(n.as<A::Identifier>().name());
                if (found != captures.end()) return A::Identifier(registry, found->second).node();
            }
            if (n.is<A::NamedType>()) {
                auto found = captures.find(n.as<A::NamedType>().name());
                if (found != captures.end()) return A::NamedType(registry, found->second).node();
            }
            return {};
        };
        result.emplace_back(edit.adopt(nested.node()));
    }
    return result;
}
}
