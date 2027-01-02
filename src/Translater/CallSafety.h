#pragma once

#include "Elite/Translater/PassManager.h"
#include <set>
#include <optional>
#include <span>
#include <memory>
#include <tuple>

namespace Elite::Translater::Safety {

using Function = const IR::FunctionSymbol*;
using Binding = const IR::VariableSymbol*;

// Identities belong to one IR context. Complement is always relative to an
// explicit domain, including when more packages are loaded later.
class FunctionSet {
    std::set<Function> members;
public:
    FunctionSet(std::initializer_list<Function> initial = {}) : members(initial) {}
    bool contains(Function f) const { return members.contains(f); }
    bool empty() const { return members.empty(); }
    bool subset(const FunctionSet& domain) const;
    FunctionSet operator|(const FunctionSet&) const;
    FunctionSet operator&(const FunctionSet&) const;
    FunctionSet operator-(const FunctionSet&) const;
    FunctionSet complement(const FunctionSet& domain) const { return domain - *this; }
    auto begin() const { return members.begin(); }
    auto end() const { return members.end(); }
    bool operator==(const FunctionSet&) const = default;
};

// Symbolic bounds denote the same immutable value only when their identity
// matches. Offsets are relative to a common root, in the same units.
struct Bound {
    std::optional<uint64_t> constant;
    Binding symbol = nullptr;
    auto operator<=>(const Bound&) const = default;
};
// Half-open element offsets relative to the projected storage.
enum class Storage { Shared, Direct };
struct Region {
    Binding root = nullptr;
    Bound first, last;
    Storage storage = Storage::Shared;
    std::vector<const IR::FieldSymbol*> fields;
    auto operator<=>(const Region&) const = default;
};
enum class Verdict { Proven, Conflict, Unknown };
Verdict disjoint(const Region&, const Region&);
// Requires separately checked slice bounds and live backing storage.
Verdict disjoint(const IR::ValueExpr&, const IR::ValueExpr&);

enum class Effect { Read, Write, Escape, Release, ReturnAlias, Consume, Invalidate };
// Evidence is not part of the fixed-point key. A recursive call must
// not create a new fact merely by making a longer witness.
struct Step {
    Function caller;
    const IR::IRNode* site;
    std::shared_ptr<const Step> next;
};
using Trace = std::shared_ptr<const Step>;
struct Access {
    Effect kind;
    Binding root; // nullptr means unknown storage
    Trace trace;
    auto key() const { return std::tie(kind, root); }
    auto operator<=>(const Access& rhs) const { return key() <=> rhs.key(); }
    bool operator==(const Access& rhs) const { return key() == rhs.key(); }
};
struct Invocation {
    Function target;
    std::vector<Binding> arguments;
    Trace trace;
    auto key() const { return std::tie(target, arguments); }
    auto operator<=>(const Invocation& rhs) const { return key() <=> rhs.key(); }
    bool operator==(const Invocation& rhs) const { return key() == rhs.key(); }
};
struct Callback {
    Binding formal;
    std::vector<Binding> arguments;
    bool returned = false;
    Trace trace;
    auto key() const { return std::tie(formal, arguments, returned); }
    auto operator<=>(const Callback& rhs) const { return key() <=> rhs.key(); }
    bool operator==(const Callback& rhs) const { return key() == rhs.key(); }
};
// A result-specific lower bound on the initialized prefix in elements.
// No entry means no guarantee. Different exits with the same result meet.
using Prefixes = std::map<Binding, uint64_t>;
using Outcomes = std::map<int64_t, Prefixes>;
struct Summary {
    std::set<Invocation> calls;
    std::set<Access> effects;
    std::set<Binding> preconditions; // storage required by indirect accesses
    Outcomes initialized;
    uint64_t initializedPrefix(Binding buffer, int64_t result) const;
    // A callback formal is an obligation on the caller. Unknown covers
    // unresolved calls and analyses that ran out of budget.
    std::set<Callback> callbacks;
    bool unknown = false;
    bool operator==(const Summary&) const = default;
};
struct Results {
    std::set<Binding> fresh; // unchanged locals initialized by a proven allocation
    std::map<Function, Summary> functions;
    size_t evaluations = 0;
    std::map<Function, size_t> component; // callee-first SCC numbers
};
Results analyze(std::span<const IR::Module* const> modules, size_t limit = 4096,
                const FunctionSet& invalidators = {});
struct CallAnalysis {
    Results operator()(const IR::Module&) const;
};

// Match calls nested inside an active function. Storage slots are zero based.
// Distinct formals may alias: a caller must discharge that obligation.
struct Rule {
    FunctionSet active, forbidden;
    size_t protectedSlot = 0, modifiedSlot = 0;
};
class Constraints {
    std::vector<Rule> rules;
public:
    void add(Rule);
    Verdict check(const IR::FunctionDecl&, const Results&) const;
    void verify(const IR::FunctionDecl&, const Results&) const;
};
}
