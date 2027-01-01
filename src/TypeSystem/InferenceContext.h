#pragma once
#include "ConstraintSolver.h"
#include <optional>

namespace Elite::TypeSystem {

// Index in source order, before named arguments are permuted. The translator
// retains source ranges so the solver need not own AST nodes.
struct ConstraintOrigin {
    enum Kind { Result, Argument, Literal, LambdaParameter, LambdaBody, FunctionParameter };
    Kind kind;
    size_t index = 0;
};

struct InferenceFailure {
    enum Kind { Missing, Rejected, Conflict };
    Kind kind;
    size_t variable;
    IR::Types inputs;
    std::optional<ConstraintOrigin> origin;
    std::optional<ConstraintOrigin> previous;
};

struct InferenceResult {
    IR::Types bindings;
    std::optional<InferenceFailure> failure;
};

// One context per candidate. Slots are local even when two declarations
// share the same interned placeholder. The policy belongs to the caller.
class InferenceContext {
public:
    using Resolve = std::function<const IR::Type*(size_t, const IR::Types&)>;
    InferenceContext(const IR::Types&, Resolve);
    bool equal(TypeTerm, const IR::Type&, ConstraintOrigin);
    bool argument(TypeTerm, const IR::Type&, ConstraintOrigin);
    void result(TypeTerm, const IR::Type&);
    void flow(const IR::Type& from, const IR::Type& to, ConstraintOrigin);
    const IR::Type* resolve(size_t) const;
    const std::optional<InferenceFailure>& failure() const { return conflict; }
    InferenceResult solve(bool partial = false) const;
private:
    struct Link { size_t from, to; ConstraintOrigin origin; };
    IR::Types tokens;
    ConstraintSolver solver;
    Resolve policy;
    std::vector<std::optional<ConstraintOrigin>> origins;
    std::vector<Link> links;
    std::optional<InferenceFailure> conflict;
    size_t slot(const IR::Type&) const;
};
}
