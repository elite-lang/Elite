#pragma once
#include "ComptimeValue.h"
#include <functional>

namespace Elite::Translater {
// A single subscript addresses flattened storage. Multiple subscripts
// must fit each dimension independently, even when the flat offset fits.
template<class Index>
size_t arrayOffset(const IR::ArrayType* array, uint64_t length, size_t rank, Index index) {
    if (rank != 1 && (!array || rank != array->shape.size()))
        throw std::invalid_argument("Compile-time array index rank mismatch");
    uint64_t flat = 0;
    for (size_t i = 0; i < rank; ++i) {
        const auto extent = rank == 1 ? length : array->shape[i];
        const auto n = static_cast<uint64_t>(index(i));
        if (n >= extent) throw std::invalid_argument("Compile-time evaluation: array index out of bounds");
        flat = flat * extent + n;
    }
    return flat;
}

enum class Flow { Next, Return, Break, Continue };

namespace CT {
// Argument expressions belong to the caller. Bind each completed argument
// before interpreting the next formal, whose type may depend on it.
template<class Params, class Argument, class Bind, class Body>
Value call(unsigned& depth, const std::string& name, const Params& params, size_t count,
           bool needsResult, Argument argument, Bind bind, Body body) {
    if (count != params.size()) throw std::invalid_argument("Wrong argument count: " + name);
    if (depth >= 64) throw std::invalid_argument("Compile-time call depth limit exceeded: " + name);
    ++depth;
    struct Guard { unsigned& depth; ~Guard() { --depth; } } guard{depth};
    for (size_t i = 0; i < count; ++i) {
        Local local(argument(i));
        if (!bind(params[i], std::move(local)))
            throw std::invalid_argument("Invalid compile-time argument in " + name);
    }
    Value result;
    auto flow = body(result);
    if (flow == Flow::Break || flow == Flow::Continue)
        throw std::invalid_argument("Compile-time jump outside loop: " + name);
    if (needsResult && flow != Flow::Return)
        throw std::invalid_argument("Missing compile-time return: " + name);
    return result;
}
}

// Metadata needs lazy AST translation, ordinary values use lowered IR.
// Both stages propagate jumps and run the for-step on continue.
template<class Items, class Exec>
Flow executeSequence(const Items& items, Exec exec) {
    for (auto item : items) {
        auto flow = exec(item);
        if (flow != Flow::Next) return flow;
    }
    return Flow::Next;
}

template<class Condition, class Body, class Step>
Flow executeLoop(IR::WhileStmt::Test test, Condition condition, Body body, Step step) {
    using Test = IR::WhileStmt::Test;
    bool first = test != Test::While;
    while (first || condition() != (test == Test::DoUntil)) {
        first = false;
        auto flow = body();
        if (flow == Flow::Return) return flow;
        if (flow == Flow::Break) break;
        step();
    }
    return Flow::Next;
}

// Only a staged evaluation can request a missing formal. Ordinary eval
// still diagnoses attempts to read runtime storage immediately.
struct RequiredLocal : std::invalid_argument {
    RequiredLocal() : std::invalid_argument("compile-time evaluation cannot access runtime storage") {}
};
struct RequiredParameter : std::invalid_argument {
    const IR::ParameterSymbol& parameter;
    explicit RequiredParameter(const IR::ParameterSymbol& p)
        : std::invalid_argument("compile-time argument required for " + p.name +
                                ": cannot access runtime storage"), parameter(p) {}
};
using ResolveGeneric = std::function<const IR::FunctionDecl&(const IR::FunctionSymbol&, const IR::Type&)>;
using ResolveBody = std::function<const IR::FunctionDecl&(const IR::FunctionSymbol&)>;
// Supplied only for the dynamic extent of an imported semantic rule.
using SemanticQuery = std::function<CT::Value(const std::string&, const std::vector<CT::Value>&)>;
CT::Value evaluateValue(const IR::ValueExpr&, const ResolveBody&, unsigned& budget, unsigned& depth, bool staged,
                        const SemanticQuery* query = nullptr, const ResolveGeneric& generic = {});
const IR::ValueExpr& emitConstant(IR::IRContext&, IR::Origin, const IR::Type&, const CT::Value&, unsigned& budget);
inline const IR::ValueExpr& foldValue(IR::IRContext& ctx, IR::Origin origin, const IR::ValueExpr& expr,
                                      const ResolveBody& resolve, unsigned& budget, bool staged = false) {
    unsigned depth = 0;
    auto value = evaluateValue(expr, resolve, budget, depth, staged);
    return emitConstant(ctx, origin, expr.type, value, budget);
}
}
