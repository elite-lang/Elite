#pragma once
#include "CallSafety.h"
#include "ValueFlow.h"
#include "IR/ControlFlow.h"

namespace Elite::Translater::Safety {
// When unknown is set, absence from known is not proof of safety.
template<class T> struct MaySet {
    std::set<T> known;
    bool unknown = false;
};
// Call edges already live in the cached summary. Borrow the potentially
// large transitive set instead of duplicating it for another consumer.
struct CallView {
    const std::set<Invocation>& known;
    bool unknown;
};
struct Lifetime {
    bool assignedBefore, assignedAfter, liveBefore, liveAfter;
    bool addressed, escapes;
    std::optional<size_t> readVersion, writeVersion;
};

// One immutable IR snapshot. Shared also by the cross-package verifier.
class Regions {
    ModuleAnalyses* analyses;
    mutable std::map<const IR::Expr*, Region> cache;
    Bound endpoint(const IR::ValueExpr*) const;
    Region describe(const IR::Expr&) const;
public:
    explicit Regions(ModuleAnalyses* a = nullptr) : analyses(a) {}
    const Region& get(const IR::Expr&) const;
    Verdict alias(const IR::Expr& a, const IR::Expr& b) const { return disjoint(get(a), get(b)); }
};

// References and access point IDs are valid until the next IR replacement.
class Queries {
    ModuleAnalyses& analyses;
public:
    explicit Queries(ModuleAnalyses& a) : analyses(a) {}
    const IR::ControlFlow* cfg(Function) const;
    const VariableGraph* accesses(Function) const;
    const Summary* summary(Function) const;
    CallView calls(Function) const;
    const MaySet<Region>& reads(Function) const;
    const MaySet<Region>& writes(Function) const;
    const MaySet<Binding>& escapes(Function) const;
    const MaySet<Binding>& returnsAlias(Function) const;
    const Region& region(const IR::Expr&) const;
    // Proven = disjoint, Conflict = overlap, Unknown = may alias.
    Verdict alias(const IR::Expr&, const IR::Expr&) const;
    // Point IDs index accesses(f)->points. Missing facts stay unknown.
    std::optional<Lifetime> lifetime(Function, size_t point) const;
    std::optional<Interval> range(Function, size_t point) const;
};
}
