#include "InferenceContext.h"
#include <algorithm>

namespace Elite::TypeSystem {
using namespace IR;

InferenceContext::InferenceContext(const Types& variables, Resolve resolve)
    : tokens(variables), solver(tokens), policy(std::move(resolve)), origins(tokens.size()) {}

size_t InferenceContext::slot(const Type& token) const {
    auto it = std::ranges::find(tokens, &token);
    if (it == tokens.end()) throw std::invalid_argument("Foreign inference variable");
    return it - tokens.begin();
}

bool InferenceContext::equal(TypeTerm pattern, const Type& actual, ConstraintOrigin at) {
    if (conflict) return false;
    if (!solver.equal(pattern, actual)) {
        // Structural matching is transactional. Revisit just the failed
        // match to identify the two incompatible invariant components.
        auto earlier = origins;
        Types seen(tokens.size());
        pattern.match(actual, [&](auto& token, auto& value) {
            auto i = slot(token);
            auto exact = solver.exact(i);
            auto first = exact ? exact : seen[i];
            if (first && first != &value) {
                conflict = InferenceFailure{InferenceFailure::Conflict, i, {first, &value}, at, earlier[i]};
                return false;
            }
            if (!exact) { seen[i] = &value; earlier[i] = at; }
            return true;
        });
        return false;
    }
    pattern.match(actual, [&](auto& token, auto&) {
        origins[slot(token)] = at;
        return true;
    });
    return true;
}

bool InferenceContext::argument(TypeTerm term, const Type& actual, ConstraintOrigin at) {
    if (term.pattern.kind != TypeKind::Parameter)
        return numeric(term.pattern) || equal(term, actual, at);
    auto i = slot(term.pattern);
    if (!solver.exact(i)) origins[i] = at;
    return solver.argument(term, actual);
}

void InferenceContext::result(TypeTerm term, const Type& hint) {
    solver.result(term, hint);
    for (size_t i = 0; i < tokens.size(); ++i)
        if (!origins[i] && !solver.inputs(i).empty()) origins[i] = ConstraintOrigin{ConstraintOrigin::Result};
}

void InferenceContext::flow(const Type& from, const Type& to, ConstraintOrigin at) {
    if (&from != &to) links.push_back({slot(from), slot(to), at});
}

const Type* InferenceContext::resolve(size_t i) const {
    return policy(i, solver.inputs(i));
}

InferenceResult InferenceContext::solve(bool partial) const {
    if (conflict) return {{}, conflict};
    Types bindings(tokens.size());
    auto sources = origins;
    for (size_t i = 0; i < tokens.size(); ++i) {
        auto inputs = solver.inputs(i);
        if (inputs.empty()) continue;
        bindings[i] = policy(i, inputs);
        if (!bindings[i])
            return {{}, InferenceFailure{InferenceFailure::Rejected, i, inputs, sources[i], {}}};
    }

    // A returned parameter supplies evidence in either direction. Never
    // overwrite independent bounds: the lambda checker validates conversions.
    // Read a snapshot per round, so sibling order cannot affect propagation.
    bool changed = !links.empty();
    while (changed) {
        changed = false;
        std::vector<Types> pending(tokens.size());
        for (auto [from, to, origin] : links) {
            if (!bindings[from]) std::swap(from, to);
            if (!bindings[from] || bindings[to]) continue;
            auto& inputs = pending[to];
            if (std::ranges::find(inputs, bindings[from]) == inputs.end()) inputs.push_back(bindings[from]);
            sources[to] = origin;
        }
        for (size_t i = 0; i < pending.size(); ++i) {
            if (pending[i].empty()) continue;
            bindings[i] = policy(i, pending[i]);
            if (bindings[i]) changed = true;
        }
    }
    for (size_t i = 0; i < bindings.size(); ++i) {
        if (bindings[i]) continue;
        if (!partial) return {{}, InferenceFailure{InferenceFailure::Missing, i, {}, sources[i], {}}};
        bindings[i] = tokens[i];
    }
    return {std::move(bindings), {}};
}
}
