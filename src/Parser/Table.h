#pragma once

#include "Sdf.h"
#include <bitset>
#include <mutex>
#include <set>
#include <tuple>

namespace Elite::Sdf {

struct RecoveryData {
    std::map<NodeId, size_t> byNode;
    std::vector<Repair> entries;
    size_t pathLength = 0;
};

using Productions = std::vector<Production>;

struct ResultData {
    std::shared_ptr<const Productions> productions;
    std::vector<ForestNode> forest;
    std::vector<NodeId> roots;
    size_t offset = 0;
    std::string error;
    std::unique_ptr<RecoveryData> recovery;

    void retainReachable();
};

using Bytes = std::bitset<256>;
struct Symbol {
    std::string sort; // empty for a character class
    Bytes chars;
    char insertable = 0;
};

struct Rule {
    std::string sort, constructor;
    Declaration origin;
    std::vector<Symbol> rhs;
    bool lexical = false;
    std::string group, assoc;
    bool bracket = false;
    bool recovery = false;
    std::string expected;
    std::set<size_t> left, right;
    // Positions where a shorter alternative can steal a dangling suffix.
    std::map<size_t, std::set<size_t>> danglingSuffix, danglingPrefix;
};

struct State {
    std::map<unsigned char, size_t> shifts;
    std::map<size_t, size_t> gotos; // indexed by production
    std::vector<size_t> reductions;
    bool accept = false;
};

struct Table {
    std::shared_ptr<const Productions> productions;
    std::vector<Rule> rules, repairs;
    std::map<std::string, std::vector<size_t>> bySort;
    std::map<std::string, Bytes> forbiddenFollow;
    std::map<std::string, std::set<std::string>> rejected;
    std::set<std::pair<std::string, std::string>> tighter;
    std::vector<State> states;

    void build();
    std::set<std::string> tracked;
    std::shared_ptr<const Table> recoveryTable() const;

private:
    mutable std::once_flag recoveryOnce;
    mutable std::shared_ptr<const Table> recoveryCache;
    void buildRecovery(Table& out) const;
};

} // namespace Elite::Sdf
