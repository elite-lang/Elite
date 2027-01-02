#pragma once
#include <algorithm>
#include <functional>
#include "AST/EliteNodes.h"
#include "IR/Reflection.h"
#include "TypeSystem/ConstraintSolver.h"
#include <map>
#include <optional>

#include <variant>

namespace Elite::TypeSystem {
// Exact structural evidence for omitted leading parameters. Keep type
// identities intact until a caller actually needs to serialize syntax.
using ParameterBinding = std::variant<const IR::Type*, uint64_t>;
inline std::vector<ParameterBinding> inferParameterPrefix(
        const std::vector<AST::Parameter>& params, size_t missing,
        IR::TypeContext& types, const std::function<const IR::Type&(size_t)>& placeholder,
        const std::function<const IR::Type&(size_t)>& evidence) {
    if (missing > params.size()) throw std::invalid_argument("Invalid parameter prefix");
    std::map<std::string, size_t> variables;
    std::map<std::string, std::optional<uint64_t>> lengths;
    IR::Types tokens;
    std::vector<std::string> names;
    for (size_t i = 0; i < missing; ++i) {
        auto p = params[i];
        auto name = p.name().name();
        names.push_back(name);
        if (p.type().is<AST::ApplyType>() && p.type().as<AST::ApplyType>().name() == "Type") {
            variables.emplace(name, tokens.size());
            tokens.push_back(&placeholder(tokens.size()));
            continue;
        }
        if (!p.type().is<AST::NamedType>()) throw std::invalid_argument("Cannot infer " + name);
        auto kind = p.type().as<AST::NamedType>().name();
        if (kind == "Type") {
            variables.emplace(name, tokens.size());
            tokens.push_back(&placeholder(tokens.size()));
        } else if (dynamic_cast<const IR::IntegerType*>(IR::builtinType(types, kind))) {
            lengths.emplace(name, std::nullopt);
        } else throw std::invalid_argument("Cannot infer " + name);
    }
    ConstraintSolver solver(tokens);
    for (size_t i = missing; i < params.size(); ++i) {
        auto pattern = params[i].type();
        if (pattern.is<AST::ApplyType>() && pattern.as<AST::ApplyType>().name() == "Fn") {
            auto signature = dynamic_cast<const IR::FunctionType*>(&evidence(i - missing));
            auto args = pattern.as<AST::ApplyType>().arguments();
            if (!signature || args.size() != signature->parameters.size() + 1)
                throw std::invalid_argument("Expected matching function signature for parameter inference");
            for (size_t j = 0; j < args.size(); ++j) {
                if (!args[j].is<AST::NamedType>()) continue;
                auto variable = variables.find(args[j].as<AST::NamedType>().name());
                if (variable == variables.end()) continue;
                auto& actual = j == signature->parameters.size() ? signature->result : *signature->parameters[j];
                if (!solver.equal({*tokens[variable->second]}, actual))
                    throw std::invalid_argument("Conflicting types for " + variable->first);
            }
            continue;
        }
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
                throw std::invalid_argument("Expected array argument for parameter inference");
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
    std::vector<ParameterBinding> prefix;
    for (auto& name : names) {
        if (auto it = variables.find(name); it != variables.end()) {
            auto type = solver.exact(it->second);
            if (!type)
                throw std::invalid_argument("Cannot infer type argument: " + name);
            prefix.emplace_back(type);
        } else {
            auto length = lengths.at(name);
            if (!length) throw std::invalid_argument("Cannot infer length: " + name);
            prefix.emplace_back(*length);
        }
    }
    return prefix;
}
}
