#pragma once
#include "IR/Type.h"
#include <functional>

namespace Elite::TypeSystem {

// An unresolved parameter is represented by an interned IR TypeParameter.
// Only the solved, concrete types may enter function bodies.
struct TypeTerm {
    const IR::Type& pattern;
    bool match(const IR::Type&, const std::function<bool(const IR::Type&, const IR::Type&)>&) const;
    bool concrete() const;
};

bool numeric(const IR::Type&);
bool lossless(const IR::Type&, const IR::Type&);

class ConstraintSolver {
    struct Bounds {
        const IR::Type* exact = nullptr;
        IR::Types lower;
        const IR::Type* hint = nullptr;
    };
    IR::Types variables;
    std::vector<Bounds> bounds;
    Bounds& variable(const IR::Type&);
public:
    explicit ConstraintSolver(const IR::Types& tokens) : variables(tokens), bounds(tokens.size()) {}
    // Structural equality fixes a variable. Direct arguments may widen.
    bool equal(TypeTerm, const IR::Type&);
    bool argument(TypeTerm, const IR::Type&);
    void result(TypeTerm, const IR::Type&);
    IR::Types inputs(size_t) const;
    const IR::Type* exact(size_t i) const { return bounds.at(i).exact; }

    using Cost = std::function<int(const IR::Type&, const IR::Type&)>;
    using Rank = std::function<int64_t(const IR::Type&, int64_t)>;
    using Accept = std::function<bool(const IR::Type&)>;
    static const IR::Type* common(IR::TypeContext&, const IR::Types&, const Cost&, const Rank&, const Accept&, bool diagnose);
};
}
