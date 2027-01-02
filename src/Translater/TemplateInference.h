#pragma once
#include <algorithm>
#include <functional>
#include "AST/EliteNodes.h"
#include "IR/Reflection.h"
#include "TypeSystem/ConstraintSolver.h"
#include <map>
#include <optional>

namespace Elite::Translater {
// Positional shorthand omits a prefix. Evidence comes from supplied values,
// never from the arguments of the generated runtime constructor.
inline std::vector<AST::TypeExpr> inferTemplatePrefix(
        const AST::Registry& r, const std::vector<AST::Syntax>& params, size_t missing,
        IR::TypeContext& types, const std::function<const IR::Type&(size_t)>& placeholder,
        const std::function<const IR::Type&(size_t)>& evidence) {
    std::map<std::string, size_t> variables;
    std::map<std::string, std::optional<uint64_t>> lengths;
    IR::Types tokens;
    std::vector<std::string> names;
    for (size_t i = 0; i < missing; ++i) {
        auto p = params[i].as<AST::Parameter>();
        auto name = p.name().name();
        names.push_back(name);
        if (!p.type().is<AST::NamedType>()) throw std::invalid_argument("Cannot infer " + name);
        auto kind = p.type().as<AST::NamedType>().name();
        if (kind == "Type") {
            variables.emplace(name, tokens.size());
            tokens.push_back(&placeholder(tokens.size()));
        } else if (dynamic_cast<const IR::IntegerType*>(IR::builtinType(types, kind))) {
            lengths.emplace(name, std::nullopt);
        } else throw std::invalid_argument("Cannot infer " + name);
    }
    TypeSystem::ConstraintSolver solver(tokens);
    for (size_t i = missing; i < params.size(); ++i) {
        auto pattern = params[i].as<AST::Parameter>().type();
        std::vector<AST::Expr> dims;
        if (pattern.is<AST::ArrayType>()) {
            auto array = pattern.as<AST::ArrayType>();
            if (!array.size()) continue;
            dims.push_back(array.size().value());
            pattern = array.element();
        } else if (pattern.is<AST::RectArrayType>()) {
            auto array = pattern.as<AST::RectArrayType>();
            dims = array.remaining();
            dims.insert(dims.begin(), array.first());
            pattern = array.element();
        }
        auto variable = pattern.is<AST::NamedType>()
            ? variables.find(pattern.as<AST::NamedType>().name()) : variables.end();
        auto dimension = [&](AST::Expr d) {
            return d.is<AST::Identifier>() ? lengths.find(d.as<AST::Identifier>().name()) : lengths.end();
        };
        if (variable == variables.end() && std::ranges::none_of(dims, [&](auto d) {
                return dimension(d) != lengths.end();
            })) continue;
        auto actual = &evidence(i - missing);
        // List literals initially have nested array types. Already typed
        // rectangular values expose all dimensions in one shape.
        size_t axis = 0;
        while (axis < dims.size()) {
            auto array = dynamic_cast<const IR::ArrayType*>(actual);
            if (!array || array->shape.size() > dims.size() - axis)
                throw std::invalid_argument("Expected array argument for template inference");
            for (auto size : array->shape) {
                auto it = dimension(dims[axis++]);
                if (it == lengths.end()) continue;
                if (it->second && *it->second != size)
                    throw std::invalid_argument("Conflicting lengths for " + it->first);
                it->second = size;
            }
            actual = &array->element;
        }
        if (variable != variables.end() && !solver.equal({*tokens[variable->second]}, *actual))
            throw std::invalid_argument("Conflicting types for " + variable->first);
    }
    std::vector<AST::TypeExpr> prefix;
    for (auto& name : names) {
        if (auto it = variables.find(name); it != variables.end()) {
            auto type = solver.exact(it->second);
            if (!type || IR::builtinType(types, IR::typeName(*type)) != type)
                throw std::invalid_argument("Cannot infer type argument: " + name);
            prefix.emplace_back(AST::NamedType(r, IR::typeName(*type)));
        } else {
            auto length = lengths.at(name);
            if (!length) throw std::invalid_argument("Cannot infer length: " + name);
            prefix.emplace_back(AST::ValueArgument(r, AST::IntLiteral(r, *length)));
        }
    }
    return prefix;
}
}
