#pragma once
#include "CallSafety.h"
#include <algorithm>
#include <iterator>

namespace Elite::Translater::Safety {
// Ordinary overloads and monomorphizations have unique IR symbols. Erased
// generics share a symbol, so their concrete descriptor is part of the key.
struct Domain {
    FunctionSet finite;
    bool inverted = false;
    using Instance = std::pair<Function, const IR::Type*>;
    std::set<Instance> bound;

    Domain operator~() const { return {finite, !inverted, bound}; }
    Domain operator&(const Domain& rhs) const {
        if (!inverted && rhs.inverted) return rhs & *this;
        Domain out;
        auto dest = std::inserter(out.bound, out.bound.end());
        if (inverted && rhs.inverted) {
            out.inverted = true;
            out.finite = finite | rhs.finite;
            std::ranges::set_union(bound, rhs.bound, dest);
        } else if (inverted) {
            out.finite = rhs.finite - finite;
            std::ranges::set_difference(rhs.bound, bound, dest);
        } else {
            out.finite = finite & rhs.finite;
            std::ranges::set_intersection(bound, rhs.bound, dest);
        }
        return out;
    }
    Domain operator|(const Domain& rhs) const { return ~(~*this & ~rhs); }
    Domain operator-(const Domain& rhs) const { return *this & ~rhs; }
    bool empty() const { return !inverted && finite.empty() && bound.empty(); }
    bool operator==(const Domain&) const = default;
};

struct Contract {
    enum Kind { During, Disjoint, Member, LessEqual, EqualSize, ResultBound, Initialized, WhileLive, Ownership, Reads } kind;
    Domain targets;
    Domain forbidden;
    size_t first = 0, second = 1;
};

void verifyContracts(std::span<const IR::Module* const>, std::span<const Contract>);
}
