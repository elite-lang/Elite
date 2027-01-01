#include "ConstraintSolver.h"
#include "IR/Reflection.h"
#include <algorithm>
#include <limits>
namespace Elite::TypeSystem {
using namespace IR;

bool numeric(const Type& type) {
    return type.kind == TypeKind::Integer || type.kind == TypeKind::Float;
}

// A package may restrict or rank safe conversions, never turn an explicit
// narrowing cast into an implicit one. Check the entire source range.
bool lossless(const Type& from, const Type& to) {
    auto src = dynamic_cast<const IntegerType*>(&from);
    auto dst = dynamic_cast<const IntegerType*>(&to);
    if (dst)
        return src && (!src->isSigned || dst->isSigned) &&
               src->bits - src->isSigned <= dst->bits - dst->isSigned;
    auto fp = dynamic_cast<const FloatType*>(&to);
    if (!fp) return false;
    if (src) return src->bits - src->isSigned <= (fp->bits == 32 ? 24u : 53u);
    auto real = dynamic_cast<const FloatType*>(&from);
    return real && real->bits <= fp->bits;
}

// Match invariant components before ranking scalar conversions. The final
// substituted signature also checks the ABI, which can depend on T.
bool TypeTerm::match(const Type& actual,
                     const std::function<bool(const Type&, const Type&)>& bind) const {
    if (pattern.kind == TypeKind::Parameter) return bind(pattern, actual);
    if (pattern.kind != actual.kind) return false;
    if (auto fn = dynamic_cast<const FunctionType*>(&pattern)) {
        auto& value = static_cast<const FunctionType&>(actual);
        if (fn->parameters.size() != value.parameters.size()) return false;
        for (size_t i = 0; i < fn->parameters.size(); ++i)
            if (!TypeTerm{*fn->parameters[i]}.match(*value.parameters[i], bind)) return false;
        return TypeTerm{fn->result}.match(value.result, bind);
    }
    if (auto array = dynamic_cast<const ArrayType*>(&pattern)) {
        auto& value = static_cast<const ArrayType&>(actual);
        return array->shape == value.shape && TypeTerm{array->element}.match(value.element, bind);
    }
    if (auto heap = dynamic_cast<const HeapArrayType*>(&pattern)) {
        auto& value = static_cast<const HeapArrayType&>(actual);
        return heap->rank == value.rank && TypeTerm{heap->element}.match(value.element, bind);
    }
    if (auto ptr = dynamic_cast<const PointerType*>(&pattern)) {
        auto& value = static_cast<const PointerType&>(actual);
        return ptr->writable == value.writable && TypeTerm{ptr->element}.match(value.element, bind);
    }
    return &pattern == &actual;
}

bool TypeTerm::concrete() const {
    return match(pattern, [](auto&, auto&) { return false; });
}

ConstraintSolver::Bounds& ConstraintSolver::variable(const Type& token) {
    return bounds.at(std::ranges::find(variables, &token) - variables.begin());
}

bool ConstraintSolver::equal(TypeTerm term, const Type& value) {
    auto saved = bounds;
    bool matched = term.match(value, [&](auto& token, auto& type) {
        auto& exact = variable(token).exact;
        if (exact && exact != &type) return false;
        exact = &type;
        return true;
    });
    if (!matched) bounds = std::move(saved);
    return matched;
}

bool ConstraintSolver::argument(TypeTerm term, const Type& value) {
    if (term.pattern.kind != TypeKind::Parameter)
        return numeric(term.pattern) || equal(term, value);
    auto& lower = variable(term.pattern).lower;
    if (std::ranges::find(lower, &value) == lower.end()) lower.push_back(&value);
    return true;
}

// A result context supplies missing evidence, never overrides an argument.
// Ignore incomplete structural matches without committing partial bindings.
void ConstraintSolver::result(TypeTerm term, const Type& value) {
    auto saved = bounds;
    if (!term.match(value, [&](auto& token, auto& type) {
        auto& hint = variable(token).hint;
        if (hint && hint != &type) return false;
        hint = &type;
        return true;
    })) bounds = std::move(saved);
}

Types ConstraintSolver::inputs(size_t i) const {
    auto& b = bounds.at(i);
    if (b.exact) return {b.exact};
    if (b.lower.empty() && b.hint) return {b.hint};
    return b.lower;
}

const Type* ConstraintSolver::common(TypeContext& types, const Types& bounds, const Cost& implicitCost,
                                     const Rank& rank, const Accept& accepts, bool diagnose) {
    if (bounds.empty()) return nullptr;
    if (bounds.size() == 1) return accepts(*bounds.front()) ? bounds.front() : nullptr;
    for (auto* t : bounds) if (!numeric(*t)) return nullptr;
    IR::Types candidates;
    for (unsigned bits : {8, 16, 32, 64}) {
        candidates.push_back(&types.integer(bits));
        candidates.push_back(&types.integer(bits, false));
    }
    for (unsigned bits : {32, 64}) candidates.push_back(&types.floating(bits));

    const IR::Type* best = nullptr;
    int64_t minimum = std::numeric_limits<int64_t>::max();
    bool tie = false;
    for (auto* target : candidates) {
        int64_t score = 0;
        for (auto* bound : bounds) {
            int cost = implicitCost(*bound, *target);
            if (cost < 0) { score = -1; break; }
            score += cost;
        }
        if (score < 0) continue;
        score = rank(*target, score);
        if (score < 0 || score > minimum || !accepts(*target)) continue;
        tie = best && score == minimum;
        minimum = score;
        best = target;
    }
    if (!best || tie) {
        if (!diagnose) return nullptr;
        std::string types;
        for (auto* bound : bounds) types += (types.empty() ? "" : ", ") + IR::typeName(*bound);
        throw std::invalid_argument((tie ? "Ambiguous common type for " : "No lossless common type for ") + types);
    }
    return best;
}
}
