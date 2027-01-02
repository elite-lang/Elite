#pragma once
#include "TypeSystem/ParameterInference.h"

namespace Elite::Translater {
// Positional shorthand omits a prefix. Evidence comes from supplied values,
// never from the arguments of the generated runtime constructor.
inline std::vector<AST::TypeExpr> inferTemplatePrefix(
        const AST::Registry& r, const std::vector<AST::Syntax>& params, size_t missing,
        IR::TypeContext& types, const std::function<const IR::Type&(size_t)>& placeholder,
        const std::function<const IR::Type&(size_t)>& evidence) {
    std::vector<AST::Parameter> formals;
    for (auto p : params) formals.push_back(p.as<AST::Parameter>());
    auto bindings = TypeSystem::inferParameterPrefix(formals, missing, types, placeholder, evidence);
    std::vector<AST::TypeExpr> prefix;
    for (size_t i = 0; i < bindings.size(); ++i) {
        if (auto t = std::get_if<const IR::Type*>(&bindings[i])) {
            auto name = IR::typeName(**t);
            if (IR::builtinType(types, name) != *t)
                throw std::invalid_argument("Cannot infer type argument: " + formals[i].name().name());
            prefix.emplace_back(AST::NamedType(r, name));
        } else {
            prefix.emplace_back(AST::ValueArgument(r, AST::IntLiteral(r, std::get<uint64_t>(bindings[i]))));
        }
    }
    return prefix;
}
}
