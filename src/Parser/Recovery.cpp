#include "Table.h"

namespace Elite::Sdf {

// Recovery is a separate grammar. Do not make punctuation nullable in the
// strict table, or let a WATER shift change the strict failure position.
std::shared_ptr<const Table> Table::recoveryTable() const
{
    std::call_once(recoveryOnce, [&] {
        auto out = std::make_shared<Table>();
        buildRecovery(*out);
        recoveryCache = std::move(out);
    });
    return recoveryCache;
}

void Table::buildRecovery(Table& out) const
{
    out.rules = rules;
    out.tighter = tighter;
    out.forbiddenFollow = forbiddenFollow;
    out.rejected = rejected;
    out.rules.insert(out.rules.end(), repairs.begin(), repairs.end());

    // Factor single punctuation terminals into real and inserted alternatives.
    // Never guess an identifier, a number, or the contents of a string.
    for (size_t i = 0; i < rules.size(); ++i) {
        if (rules[i].lexical)
            continue;
        for (size_t j = 0; j < rules[i].rhs.size(); ++j) {
            const auto& symbol = rules[i].rhs[j];
            if (!symbol.insertable)
                continue;
            Rule token;
            token.sort = "#token." + std::to_string(i) + "." + std::to_string(j);
            token.origin = rules[i].origin;
            token.rhs = {symbol};
            out.rules[i].rhs[j] = {token.sort, {}};
            out.rules.push_back(token);
            token.rhs.clear();
            token.recovery = true;
            token.expected = symbol.insertable;
            out.rules.push_back(std::move(token));
        }
    }

    // Attach water only at layout boundaries. Count one byte per deletion,
    // independently of the length of the ordinary surrounding layout.
    for (auto& [sort, ids] : bySort) {
        if (!sort.starts_with("#layout."))
            continue;
        Rule water;
        water.origin = rules[ids.front()].origin;
        water.sort = "#water." + sort;
        water.rhs = {{{}, Bytes().set()}};
        water.recovery = true;
        Rule layout;
        layout.sort = sort;
        layout.origin = water.origin;
        layout.rhs = {{sort, {}}, {water.sort, {}}};
        out.rules.push_back(std::move(water));
        out.rules.push_back(std::move(layout));
    }
    out.build();
}

Result Grammar::Parser::recover(std::string_view input, size_t maxRepairs) const
{
    auto strict = parseForest(input);
    if (strict.accepted() || !maxRepairs)
        return strict;

    Parser permissive;
    permissive.table = table->recoveryTable();
    auto storage = permissive.run(input, maxRepairs);
    auto& result = *storage;
    if (result.roots.empty())
        return strict;

    // Store the representative path first, then repairs unique to tied
    // alternatives. The node lookup indexes the same records as repairs().
    result.recovery = std::make_unique<RecoveryData>();
    auto& records = *result.recovery;
    auto record = [&](NodeId id) {
        const auto& n = result.forest[id.index];
        const auto& rule = permissive.table->rules[n.production.index];
        if (rule.recovery) {
            records.byNode.try_emplace(id, records.entries.size());
            records.entries.push_back({id, n.begin, n.end, rule.expected});
        }
    };
    std::vector<NodeId> pending{result.roots.front()};
    while (!pending.empty()) {
        auto id = pending.back();
        pending.pop_back();
        record(id);
        const auto& children = result.forest[id.index].derivations.front().children;
        pending.insert(pending.end(), children.rbegin(), children.rend());
    }
    records.pathLength = records.entries.size();
    for (size_t i = 0; i < result.forest.size(); ++i)
        if (!records.byNode.contains(NodeId{i}))
            record(NodeId{i});
    result.offset = strict.offset();
    result.error = strict.error();
    return Result(std::move(storage));
}
} // namespace Elite::Sdf
