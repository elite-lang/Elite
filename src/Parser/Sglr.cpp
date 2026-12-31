#include "Table.h"
#include <algorithm>
#include <deque>
#include <stdexcept>

namespace Elite::Sdf {

// Compute the left/right recursive slots through injections and nullable
// prefixes/suffixes. Punctuation (notably parentheses) stops reachability.
static void prepareContexts(Table& table, const std::set<std::string>& nullable)
{
    for (auto& [high, low] : table.tighter)
        table.tracked.insert(low);
    for (auto& p : table.rules)
        if (!p.assoc.empty())
            table.tracked.insert(p.group);

    for (bool left : {true, false}) {
        std::map<std::string, std::set<std::string>> reachable;
        auto scan = [&](const Rule& p, auto consume) {
            if (p.bracket || p.lexical || p.recovery)
                return;
            for (size_t n = 0; n < p.rhs.size(); ++n) {
                size_t i = left ? n : p.rhs.size() - n - 1;
                const auto& sort = p.rhs[i].sort;
                if (sort.empty())
                    break;
                consume(i, sort);
                if (!nullable.contains(sort))
                    break;
            }
        };
        for (auto& p : table.rules)
            scan(p, [&](size_t, auto& sort) { reachable[p.sort].insert(sort); });
        for (auto& [via, targets] : reachable)
            for (auto& [from, set] : reachable)
                if (from != via && set.contains(via))
                    set.insert(targets.begin(), targets.end());

        for (auto& p : table.rules)
            scan(p, [&](size_t i, auto& sort) {
                if (sort == p.sort || reachable[sort].contains(p.sort))
                    (left ? p.left : p.right).insert(i);
            });
    }

    // In IfElse > If the competing slot is inside IfElse, just before
    // "else". Follow the right edge of that statement through e.g. While.
    for (auto& p : table.rules) {
        if (p.group.empty())
            continue;
        for (auto id : table.bySort.at(p.sort)) {
            const auto& q = table.rules[id];
            if (!table.tighter.contains({p.group, q.group}) || q.rhs.size() >= p.rhs.size()
                || q.rhs.size() < 2)
                continue;
            auto same = [](const auto& a, const auto& b) {
                return a.sort == b.sort && a.chars == b.chars;
            };
            if (!q.right.empty() && std::equal(q.rhs.begin(), q.rhs.end(), p.rhs.begin(), same))
                p.danglingSuffix[q.rhs.size() - 1].insert(id);
            if (!q.left.empty() && std::equal(q.rhs.rbegin(), q.rhs.rend(), p.rhs.rbegin(), same))
                p.danglingPrefix[p.rhs.size() - q.rhs.size()].insert(id);
        }
    }
}

void Table::build()
{
    auto metadata = std::make_shared<Productions>();
    metadata->reserve(rules.size());
    for (size_t i = 0; i < rules.size(); ++i) {
        auto& p = rules[i];
        NodeKind kind = NodeKind::Syntax;
        if (p.sort.starts_with("#layout."))
            kind = NodeKind::Layout;
        else if (p.lexical)
            kind = NodeKind::Lexical;
        else if (p.sort.starts_with("#"))
            kind = NodeKind::Synthetic;
        metadata->push_back({kind, p.sort, p.constructor, p.origin, p.bracket});
        // A recovery table may have factored terminal symbols into sorts.
        p.left.clear();
        p.right.clear();
        p.danglingSuffix.clear();
        p.danglingPrefix.clear();
        bySort[p.sort].push_back(i);
    }

    productions = std::move(metadata);

    // Reject zero-consumption recursion. Otherwise a finite input may have
    // infinitely many trees, e.g. A -> B -> A or repetition of an empty sort.
    std::set<std::string> nullable;
    auto empty = [&](const Symbol& s) { return nullable.contains(s.sort); };
    bool changed;
    do {
        changed = false;
        for (auto& p : rules)
            if (!p.recovery && std::ranges::all_of(p.rhs, empty))
                changed |= nullable.insert(p.sort).second;
    } while (changed);
    std::map<std::string, std::set<std::string>> units;
    for (auto& p : rules) {
        if (p.recovery)
            continue; // A recovery step consumes budget even when it consumes no input.
        auto required = std::ranges::count_if(p.rhs, [&](auto& s) { return !empty(s); });
        for (auto& s : p.rhs) {
            if (s.sort.empty())
                continue;
            if (!bySort.contains(s.sort))
                throw std::invalid_argument("undefined sort " + s.sort + " in " + p.origin.module);
            if (required == 0 || (required == 1 && !empty(s)))
                units[p.sort].insert(s.sort);
        }
    }
    std::set<std::string> visiting, done;
    auto visit = [&](auto& self, const std::string& sort) -> void {
        if (done.contains(sort))
            return;
        if (!visiting.insert(sort).second)
            throw std::invalid_argument("zero-width recursion through " + sort);
        for (auto& next : units[sort])
            self(self, next);
        visiting.erase(sort);
        done.insert(sort);
    };
    for (auto& [sort, ids] : bySort)
        visit(visit, sort);

    prepareContexts(*this, nullable);

    using Item = std::pair<size_t, size_t>; // production and dot
    using Kernel = std::set<Item>;
    std::map<Kernel, size_t> ids;
    std::vector<Kernel> pending;
    auto intern = [&](const Kernel& k) {
        auto [it, added] = ids.emplace(k, ids.size());
        if (added)
            pending.push_back(k);
        return it->second;
    };
    intern({{0, 0}});
    for (size_t i = 0; i < pending.size(); ++i) {
        State state;
        std::map<unsigned char, Kernel> shifts;
        std::map<size_t, Kernel> gotos;
        auto seen = pending[i];
        std::vector<Item> work(seen.begin(), seen.end());
        while (!work.empty()) {
            auto [id, dot] = work.back();
            work.pop_back();
            auto& p = rules[id];
            if (dot == p.rhs.size()) {
                if (id == 0)
                    state.accept = true;
                else
                    state.reductions.push_back(id);
                continue;
            }
            auto& s = p.rhs[dot];
            if (s.sort.empty()) {
                for (unsigned c = 0; c < 256; ++c)
                    if (s.chars.test(c))
                        shifts[c].emplace(id, dot + 1);
                continue;
            }
            for (auto child : bySort[s.sort]) {
                gotos[child].emplace(id, dot + 1);
                if (seen.emplace(child, 0).second)
                    work.emplace_back(child, 0);
            }
        }
        for (auto& [c, k] : shifts)
            state.shifts[c] = intern(k);
        for (auto& [p, k] : gotos)
            state.gotos[p] = intern(k);
        states.push_back(std::move(state));
    }
}

namespace {
constexpr size_t character = static_cast<size_t>(-1);
// A packed node may be shared only by derivations with identical visible
// boundaries. A parent rejecting one derivation must not invalidate its peers.
struct Context {
    std::set<size_t> left, right;
    size_t cost = 0, skipped = 0;
    auto operator<=>(const Context&) const = default;
};

static bool summarize(const Table& table, size_t id, const std::vector<size_t>& path,
    const std::vector<Context>& contexts, const ResultData& out, Context& result, size_t budget)
{
    auto& p = table.rules[id];
    result.cost = p.recovery ? 1 : 0;
    result.skipped = p.recovery && !path.empty() ? 1 : 0;
    bool openLeft = true, openRight = true;
    auto exposes = [&](size_t node) {
        return node != character && (out.forest[node].begin == out.forest[node].end
            || (*table.productions)[out.forest[node].production.index].kind == NodeKind::Layout);
    };
    for (size_t i = 0; i < path.size(); ++i) {
        size_t node = path[path.size() - 1 - i];
        size_t opposite = path[i];
        if (!p.bracket && !p.lexical && p.sort != "#root") {
            if (openLeft && node != character) {
                auto& edge = contexts[node].left;
                result.left.insert(edge.begin(), edge.end());
            }
            if (openRight && opposite != character) {
                auto& edge = contexts[opposite].right;
                result.right.insert(edge.begin(), edge.end());
            }
        }
        openLeft &= exposes(node);
        openRight &= exposes(opposite);
        if (node == character)
            continue;
        const auto& child = contexts[node];
        result.cost += child.cost;
        result.skipped += child.skipped;
        if (result.cost > budget)
            return false;

        // A left operand competes at its right boundary and vice versa.
        // Thus Pow > Neg excludes Pow(Neg(a), b) but still allows a^-b.
        auto conflict = [&](const std::set<size_t>& boundary, bool left) {
            for (auto lower : boundary) {
                auto& q = table.rules[lower];
                if (table.tighter.contains({p.group, q.group}))
                    return true;
                if (p.group == q.group && (p.assoc == "non-assoc"
                    || p.assoc == (left ? "right" : "left")))
                    return true;
            }
            return false;
        };
        if ((p.left.contains(i) && conflict(child.right, true))
            || (p.right.contains(i) && conflict(child.left, false)))
            return false;
        if (auto it = p.danglingSuffix.find(i); it != p.danglingSuffix.end())
            for (auto lower : it->second)
                if (child.right.contains(lower))
                    return false;
        if (auto it = p.danglingPrefix.find(i); it != p.danglingPrefix.end())
            for (auto lower : it->second)
                if (child.left.contains(lower))
                    return false;
    }
    if (table.tracked.contains(p.group)) {
        // Explicit priorities can also exclude a closed production as a
        // direct operand (e.g. indexing an unparenthesized allocation).
        bool closed = p.left.empty() && p.right.empty() && !p.bracket;
        if (closed || !p.left.empty()) result.left.insert(id);
        if (closed || !p.right.empty()) result.right.insert(id);
    }
    return result.cost <= budget;
}

struct Stack {
    size_t state, offset;
    std::set<std::pair<size_t, size_t>> edges; // predecessor, forest node
};
}

Result Grammar::Parser::parseForest(std::string_view input) const
{
    return Result(run(input, 0));
}

std::shared_ptr<ResultData> Grammar::Parser::run(std::string_view input, size_t budget, const SyntaxScopes* scopes) const
{
    auto storage = std::make_shared<ResultData>();
    auto& out = *storage;
    std::vector<Context> contexts;
    std::deque<Stack> stacks;
    using Frontier = std::map<size_t, size_t>; // state -> GSS node at one position
    Frontier active;
    auto stack = [&](Frontier& f, size_t state, size_t pos) {
        auto [it, added] = f.emplace(state, stacks.size());
        if (added)
            stacks.push_back({state, pos, {}});
        return it->second;
    };
    stack(active, 0, 0);
    for (size_t pos = 0;; ++pos) {
        out.offset = pos;
        bool eof = pos == input.size();
        unsigned char ch = eof ? 0 : input[pos];
        std::map<std::tuple<size_t, size_t, Context>, size_t> packed; // (production, begin), end = pos
        // A new link may enable a reduction from an already visited stack.
        // Saturate this frontier before shifting, including nullable reductions.
        bool changed;
        do {
            changed = false;
            for (auto [state, top] : active) {
                for (auto id : table->states[state].reductions) {
                    auto& p = table->rules[id];
                    auto follow = table->forbiddenFollow.find(p.sort);
                    if (!eof && follow != table->forbiddenFollow.end() && follow->second[ch])
                        continue;
                    std::vector<size_t> path;
                    auto reduce = [&](auto& self, size_t at, size_t remaining) -> void {
                        if (remaining) {
                            // deque and set keep references stable as reductions add links.
                            for (auto [prev, node] : stacks[at].edges) {
                                path.push_back(node);
                                self(self, prev, remaining - 1);
                                path.pop_back();
                            }
                            return;
                        }
                        auto begin = stacks[at].offset;
                        // Filter before packing: inactive rules must not introduce ambiguity.
                        if (scopes) {
                            auto ranges = scopes->find(p.origin.module);
                            if (ranges != scopes->end() && std::ranges::none_of(ranges->second,
                                    [&](auto range) { return range.first <= begin && pos <= range.second; }))
                                return;
                        }
                        auto& jumps = table->states[stacks[at].state].gotos;
                        auto target = jumps.find(id);
                        if (target == jumps.end())
                            return;
                        auto reject = table->rejected.find(p.sort);
                        if (reject != table->rejected.end()
                            && reject->second.contains(std::string(input.substr(begin, pos - begin))))
                            return;
                        Context context;
                        if (!summarize(*table, id, path, contexts, out, context, budget))
                            return;
                        auto [it, fresh] = packed.emplace(std::tuple{id, begin, context}, out.forest.size());
                        if (fresh) {
                            contexts.push_back(std::move(context));
                            out.forest.push_back({ProductionId{id}, begin, pos, {}});
                        }
                        auto& alternatives = out.forest[it->second].derivations;
                        Derivation derivation;
                        for (auto child : path)
                            if (child != character)
                                derivation.children.push_back(NodeId{child});
                        std::ranges::reverse(derivation.children);
                        if (std::ranges::find(alternatives, derivation) == alternatives.end())
                            alternatives.push_back(std::move(derivation));
                        size_t to = stack(active, target->second, pos);
                        changed |= stacks[to].edges.emplace(at, it->second).second;
                    };
                    reduce(reduce, top, p.rhs.size());
                }
            }
        } while (changed);
        Frontier next;
        for (auto [state, top] : active) {
            auto& row = table->states[state];
            if (eof && row.accept)
                for (auto [prev, node] : stacks[top].edges)
                    if (prev == 0)
                        out.roots.push_back(NodeId{node});
            if (!eof && row.shifts.contains(ch)) {
                size_t to = stack(next, row.shifts.at(ch), pos + 1);
                stacks[to].edges.emplace(top, character);
            }
        }
        if (!out.roots.empty()) {
            auto score = [&](NodeId id) { return std::pair{contexts[id.index].cost, contexts[id.index].skipped}; };
            auto best = score(*std::ranges::min_element(out.roots, {}, score));
            std::erase_if(out.roots, [&](NodeId id) { return score(id) != best; });
            out.productions = table->productions;
            out.retainReachable();
            return storage;
        }
        if (next.empty()) {
            // No root can reference these partial reductions.
            std::vector<ForestNode>().swap(out.forest);
            out.error = (eof ? "unexpected end at byte " : "unexpected input at byte ") + std::to_string(pos);
            return storage;
        }
        active = std::move(next);
    }
}

// Stack reductions also create nodes for paths which never accept. Compact
// only after choosing the best roots, preserving sharing and all tied parses.
void ResultData::retainReachable()
{
    constexpr size_t missing = static_cast<size_t>(-1);
    std::vector<size_t> remap(forest.size(), missing);
    auto pending = roots;
    size_t count = 0;
    while (!pending.empty()) {
        auto id = pending.back();
        pending.pop_back();
        if (remap[id.index] != missing)
            continue;
        remap[id.index] = count++;
        for (const auto& d : forest[id.index].derivations)
            pending.insert(pending.end(), d.children.begin(), d.children.end());
    }
    if (count == forest.size())
        return;

    std::vector<ForestNode> kept(count);
    for (size_t i = 0; i < forest.size(); ++i) {
        if (remap[i] == missing)
            continue;
        auto& n = kept[remap[i]];
        n = std::move(forest[i]);
        for (auto& d : n.derivations)
            for (auto& id : d.children)
                id.index = remap[id.index];
    }
    for (auto& id : roots)
        id.index = remap[id.index];
    forest = std::move(kept);
}

size_t Result::nodeCount() const { return data->forest.size(); }

const Production& Result::production(NodeId id) const
{
    const auto rule = node(id).production;
    return data->productions->at(rule.index);
}

bool Result::accepted() const { return !roots().empty() && !recovered(); }
bool Result::recovered() const { return !repairs().empty(); }
size_t Result::offset() const { return data->offset; }
std::string_view Result::error() const { return data->error; }
std::span<const NodeId> Result::roots() const { return data->roots; }
const ForestNode& Result::node(NodeId id) const { return data->forest.at(id.index); }

std::span<const Repair> Result::repairs() const
{
    if (!data->recovery)
        return {};
    return std::span<const Repair>(data->recovery->entries).first(data->recovery->pathLength);
}

const Repair* Result::repairFor(NodeId id) const
{
    if (!data->recovery)
        return nullptr;
    const auto& index = data->recovery->byNode;
    auto it = index.find(id);
    return it == index.end() ? nullptr : &data->recovery->entries[it->second];
}

std::string Result::ambiguity() const
{
    const auto& forest = data->forest;
    const auto& roots = data->roots;
    auto describe = [&](NodeId id) {
        const auto& n = production(id);
        return n.sort + "." + n.constructor + " (" + n.origin.describe() + ")";
    };
    if (roots.size() > 1)
        return describe(roots[0]) + " or " + describe(roots[1]);

    if (std::ranges::none_of(forest, [](const ForestNode& n) { return n.derivations.size() > 1; }))
        return {};

    // Nullable list/option between two LAYOUTs can allocate the same spaces
    // to either side. Compare derivations modulo layout, retaining the identity
    // of every user production, even when its constructor is transparent.
    using Key = std::tuple<ProductionId, size_t, size_t, std::vector<size_t>>;
    std::map<Key, size_t> interned;
    std::vector<size_t> projection(forest.size());
    auto pending = roots;
    while (!pending.empty()) {
        auto id = pending.back();
        const auto& n = forest[id.index];
        if (projection[id.index]) {
            pending.pop_back();
            continue;
        }
        const auto& rule = production(id);
        if (rule.kind == NodeKind::Layout || ((rule.sort.starts_with("#repeat.") || rule.sort.starts_with("#punct.")) && n.begin == n.end)) {
            projection[id.index] = 1; // omitted
            continue;
        }
        // Evaluate shared children first, without recursing on the C++ stack.
        bool ready = true;
        for (auto& derivation : n.derivations)
            for (auto child : derivation.children)
                if (!projection[child.index]) {
                    pending.push_back(child);
                    ready = false;
                }
        if (!ready)
            continue;
        std::vector<size_t> first;
        for (const auto& derivation : n.derivations) {
            const auto& children = derivation.children;
            std::vector<size_t> key;
            for (auto child : children)
                if (projection[child.index] != 1)
                    key.push_back(projection[child.index]);
            if (&derivation == &n.derivations.front())
                first = std::move(key);
            else if (first != key) {
                auto& original = n.derivations.front().children;
                for (size_t i = 0; i < std::min(original.size(), children.size()); ++i) {
                    auto a = original[i], b = children[i];
                    if (projection[a.index] != projection[b.index])
                        return "ambiguous at byte " + std::to_string(forest[a.index].begin)
                            + ": " + describe(a) + " or " + describe(b);
                }
                return "ambiguous " + describe(id);
            }
        }
        Key key{n.production, rule.kind == NodeKind::Lexical ? n.begin : 0,
            rule.kind == NodeKind::Lexical ? n.end : 0, std::move(first)};
        projection[id.index] = interned.emplace(std::move(key), interned.size() + 2).first->second;
    }
    return {};
}

std::string Result::tree(std::string_view input) const
{
    const auto& forest = data->forest;
    const auto& roots = data->roots;
    if (roots.empty())
        throw std::logic_error(data->error);
    if (auto conflict = ambiguity(); !conflict.empty())
        throw std::logic_error(conflict);
    std::string result;
    auto print = [&](auto& self, NodeId id, bool& comma) -> void {
        auto& node = forest[id.index];
        const auto& rule = production(id);
        if (rule.kind == NodeKind::Layout)
            return;
        if (rule.kind == NodeKind::Lexical || !rule.constructor.empty()) {
            if (comma)
                result += ", ";
            comma = true;
            if (rule.kind == NodeKind::Lexical) {
                result += input.substr(node.begin, node.end - node.begin);
                return;
            }
            result += rule.constructor + "(";
            bool inner = false;
            for (auto child : node.derivations.front().children)
                self(self, child, inner);
            result += ")";
        } else {
            for (auto child : node.derivations.front().children)
                self(self, child, comma);
        }
    };
    bool comma = false;
    print(print, roots.front(), comma);
    return result;
}
} // namespace Elite::Sdf
