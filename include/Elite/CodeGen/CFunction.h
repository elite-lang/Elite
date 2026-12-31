#pragma once
#include "IR/IRBuilder.h"
#include <unordered_set>

namespace Elite::CodeGen {

// The context owns all returned nodes, including the function symbol used for recursion.
class CFunction {
public:
    struct Parameter {
        std::string name;
        const IR::Type& type;
        bool writable = false;
    };

    CFunction(IR::IRContext& context, const IR::ModuleSymbol& owner, std::string name,
              const IR::Type& result, std::initializer_list<Parameter> args)
        : ctx(context), builder(context) {
        IR::Types types;
        std::unordered_set<std::string> names;
        for (const auto& arg : args) {
            if (arg.name.empty() || !names.insert(arg.name).second)
                throw std::invalid_argument("Invalid C parameter: " + arg.name);
            types.push_back(&arg.type);
        }
        const auto& sig = builder.types.function(std::move(types), result, IR::Convention::C);
        fn = &ctx.create<IR::FunctionSymbol>({}, std::move(name), sig, &owner);
        for (const auto& arg : args)
            params.push_back(&ctx.create<IR::ParameterSymbol>({}, arg.name, arg.type, arg.writable, fn));
    }

    const IR::FunctionSymbol& symbol() const { return *fn; }
    const IR::ParameterRefExpr& parameter(std::size_t index) const {
        return ctx.create<IR::ParameterRefExpr>({}, *params.at(index));
    }
    const IR::LoadExpr& argument(std::size_t index) { return builder.load(parameter(index)); }
    const IR::DirectCallExpr& call(IR::Values args) { return builder.call(*fn, std::move(args)); }
    const IR::ReturnStmt& ret(const IR::ValueExpr& value) const {
        return ctx.create<IR::ReturnStmt>({}, *fn, &value);
    }
    const IR::ReturnStmt& ret() const { return ctx.create<IR::ReturnStmt>({}, *fn); }
    const IR::FunctionDecl& external() const {
        return ctx.create<IR::FunctionDecl>({}, *fn, params);
    }
    const IR::FunctionDecl& define(IR::Statements body) const {
        const auto& block = ctx.create<IR::BlockStmt>({}, std::move(body));
        return ctx.create<IR::FunctionDecl>({}, *fn, params, &block);
    }

private:
    IR::IRContext& ctx;
    IR::IRBuilder builder;
    const IR::FunctionSymbol* fn;
    IR::Parameters params;
};
}
