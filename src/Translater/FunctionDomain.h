#pragma once
#include "CallSafety.h"

namespace Elite::Translater::Safety {
// Represent complements by exclusions. Adding new functions to the program
// never requires re-evaluating a complement at each declaration site.
struct Domain {
    FunctionSet finite;
    bool inverted = false;

    Domain operator~() const { return {finite, !inverted}; }
    Domain operator&(const Domain& rhs) const {
        if (inverted && rhs.inverted) return {finite | rhs.finite, true};
        if (inverted) return {rhs.finite - finite};
        if (rhs.inverted) return {finite - rhs.finite};
        return {finite & rhs.finite};
    }
    Domain operator|(const Domain& rhs) const { return ~(~*this & ~rhs); }
    Domain operator-(const Domain& rhs) const { return *this & ~rhs; }
    bool empty() const { return !inverted && finite.empty(); }
    bool operator==(const Domain&) const = default;
};

struct Contract {
    enum Kind { During, Disjoint, Member } kind;
    Domain targets;
    Domain forbidden;
    size_t first = 0, second = 1;
};
}

namespace Elite::Translater::Safety {
void verifyContracts(std::span<const IR::Module* const>, std::span<const Contract>);
}
