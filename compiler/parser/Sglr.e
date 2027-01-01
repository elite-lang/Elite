import std.strings;
import std.bitset;

// Terminals are unsigned bytes. Sort 256 is reserved for the augmented start.
// Binary rules bound the number of GSS edges visited by each reduction.
// -1 ends a rule, -2 ends a diagnostic-only path without a reduction.
struct Rule { let lhs: Int; let first: Int; let second: Int; }
specialize Rules = std.Vector(Rule);
specialize Indices = std.Vector(Int);

// Follow restrictions look at the next byte. Rejections apply to the
// complete reduced span, never to prefixes of a longer identifier.
struct LexicalFilter { let symbol: Int; let follow: BitSet; let rejected: String; }
specialize LexicalFilters = std.Vector(LexicalFilter);
specialize SymbolNames = std.Vector(String);
struct ParseTable {
    let rules: Rules;
    let filters: LexicalFilters;
    let names: SymbolNames;
    let layout: Int;
}

func ruleAt(rules: Rules, index: Int) -> Rule {
    return rules.getOr(index, Rule(-1, -1, -1));
}

func at(xs: Indices, i: Int) -> Int { return xs.getOr(i, -1); }

// Item 3*r+d denotes rule r with the dot at position d.
@private func afterDot(rules: Rules, item: Int) -> Int {
    let r = ruleAt(rules, item / 3);
    if (item % 3 == 0) { return r.first; }
    if (item % 3 == 1) { return r.second; }
    return -1;
}

struct Automaton {
    let rules: Rules;
    let starts: Indices;
    let items: Indices;
    let transitions: Indices;
    let firstTransition: Indices;
    let reductionStarts: Indices;
    let reductions: Indices;
    let filters: LexicalFilters;
    let input: StringView;
    let bySort: Indices;
    let nextRule: Indices;
    let firstFilter: Indices;
    let nextFilter: Indices;
    let emptyFilter: LexicalFilter;
}

func lessItem(a: Int, b: Int) -> Bool { return a < b; }

@private func internState(t: Automaton, items: Indices) -> Int {
    let expanded = bitSet(t.bySort.size());
    for (let i = 0; i < items.size(); i++) {
        let sym = afterDot(t.rules, at(items, i));
        if (sym < 256 || !expanded.add(sym - 256)) { continue; }
        // Kernel items have a nonzero dot. Each expanded sort contributes
        // its zero-dot items once, even for left-recursive productions.
        for (let j = at(t.bySort, sym - 256); j >= 0; j = at(t.nextRule, j)) {
            items.push(j * 3);
        }
    }
    items.sortBy(lessItem);
    let n = t.starts.size() - 1;
    for (let s = 0; s < n; s++) {
        let start = at(t.starts, s);
        if (at(t.starts, s + 1) - start != items.size()) { continue; }
        let j = 0;
        while (j < items.size() && at(items, j) == at(t.items, start + j)) { j++; }
        if (j == items.size()) { return s; }
    }
    // Cache completed productions so each frontier pass visits reductions
    // only, independent of the number of possible shifts in this state.
    for (let j = 0; j < items.size(); j++) {
        let item = at(items, j);
        t.items.push(item);
        if (item >= 3 && afterDot(t.rules, item) == -1) { t.reductions.push(item / 3); }
    }
    t.reductionStarts.push(t.reductions.size());
    t.starts.push(t.items.size());
    t.firstTransition.push(-1);
    return n;
}

// Construct LR(0) goto sets lazily. All completed items remain available
// for reduction even when the same state also permits a shift.
@private func transition(t: Automaton, state: Int, sym: Int) -> Int {
    let head = at(t.firstTransition, state);
    for (let i = head; i >= 0; i = at(t.transitions, i)) {
        if (at(t.transitions, i + 1) == sym) {
            return at(t.transitions, i + 2);
        }
    }
    let next = makeIndices();
    for (let j = at(t.starts, state); j < at(t.starts, state + 1); j++) {
        let item = at(t.items, j);
        if (afterDot(t.rules, item) == sym) { next.push(item + 1); }
    }
    let target = -1;
    if (next.size() > 0) { target = internState(t, next); }
    t.firstTransition.set(state, t.transitions.size());
    t.transitions.push(head);
    t.transitions.push(sym);
    t.transitions.push(target);
    return target;
}

// Each GSS link labels a forest node. Packed alternatives point to
// child links, so new derivations do not require copying parent paths.
struct Alternative {
    let rule: Int;
    let left: Int;
    let right: Int;
    let next: Int;
}
specialize Alternatives = std.Vector(Alternative);

struct Link {
    let prev: Int;
    let sibling: Int;
    let symbol: Int;
    let begin: Int;
    let end: Int;
    let choices: Int;
}
specialize Links = std.Vector(Link);

struct StackGraph {
    let states: Indices;
    let heads: Indices;
    let offsets: Indices;
    let links: Links;
    let choices: Alternatives;
}

func linkAt(g: StackGraph, i: Int) -> Link {
    return g.links.getOr(i, Link(-1, -1, -1, -1, -1, -1));
}

func choiceAt(g: StackGraph, i: Int) -> Alternative {
    return g.choices.getOr(i, Alternative(-1, -1, -1, -1));
}

// Nodes share (input offset, state). Reductions end at the current
// frontier, shifts one byte beyond it.
@private func connect(g: StackGraph, base: Int, state: Int, prev: Int, symbol: Int,
                      rule: Int, left: Int, right: Int) -> Void {
    if (state < 0) { return; }
    let node = base;
    while (node < g.states.size() && at(g.states, node) != state) { node++; }
    if (node == g.states.size()) {
        let offset = at(g.offsets, base);
        if (rule < 0) { offset = at(g.offsets, prev) + 1; }
        g.offsets.push(offset);
        g.states.push(state);
        g.heads.push(-1);
    }
    let head = at(g.heads, node);
    let i = head;
    while (i >= 0) {
        let e = linkAt(g, i);
        if (e.prev == prev && e.symbol == symbol) {
            let k = e.choices;
            while (k >= 0) {
                let a = choiceAt(g, k);
                if (a.rule == rule && a.left == left && a.right == right) { return; }
                k = a.next;
            }
            g.links.set(i, Link(prev, e.sibling, symbol, e.begin, e.end, g.choices.size()));
            g.choices.push(Alternative(rule, left, right, e.choices));
            return;
        }
        i = e.sibling;
    }
    g.heads.set(node, g.links.size());
    g.links.push(Link(prev, head, symbol, at(g.offsets, prev), at(g.offsets, node), g.choices.size()));
    g.choices.push(Alternative(rule, left, right, -1));
}

@private func reduceEdge(t: Automaton, g: StackGraph, base: Int, prev: Int,
                         symbol: Int, id: Int, left: Int, right: Int) -> Void {
    let begin = at(g.offsets, prev);
    let end = at(g.offsets, base);
    for (let k = at(t.firstFilter, symbol - 256); k >= 0; k = at(t.nextFilter, k)) {
        let filter = t.filters.getOr(k, t.emptyFilter);
        if (filter.follow.size() > 0) {
            if (filter.follow.contains(t.input.byteAt(end))) { return; }
        } else if (end - begin == len(filter.rejected) &&
                   toString(t.input.subview(begin, end)) == filter.rejected) { return; }
    }
    connect(g, base, transition(t, at(g.states, prev), symbol), prev, symbol, id, left, right);
}

@private func reduceRule(t: Automaton, g: StackGraph, base: Int, node: Int, id: Int) -> Void {
    let r = ruleAt(t.rules, id);
    if (r.first < 0) {
        reduceEdge(t, g, base, node, r.lhs, id, -1, -1);
        return;
    }
    let i = at(g.heads, node);
    while (i >= 0) {
        let a = linkAt(g, i);
        if (r.second < 0 && a.symbol == r.first) {
            reduceEdge(t, g, base, a.prev, r.lhs, id, i, -1);
        }
        if (a.symbol == r.second) {
            let j = at(g.heads, a.prev);
            while (j >= 0) {
                let b = linkAt(g, j);
                if (b.symbol == r.first) {
                    reduceEdge(t, g, base, b.prev, r.lhs, id, j, i);
                }
                j = b.sibling;
            }
        }
        i = a.sibling;
    }
}

struct ParseResult {
    let accepted: Bool;
    let offset: Int;
    let root: Int;
    let graph: StackGraph;
    let layout: Int;
}

// Empty options between layout symbols can move the same whitespace
// from one side to the other. Compare production identities and terminal
// offsets, ignoring only layout. Bound work on cyclic nullable forests.
@private func sameDerivation(parsed: ParseResult, a: Alternative, b: Alternative) -> Bool {
    if (a.rule != b.rule) { return false; }
    let todo = makeIndices();
    todo.push(a.left);
    todo.push(b.left);
    todo.push(a.right);
    todo.push(b.right);
    let graph = parsed.graph;
    for (let i = 0; i < todo.size(); i += 2) {
        let x = at(todo, i);
        let y = at(todo, i + 1);
        if (x == y) { continue; }
        if (x < 0 || y < 0 || i / 4 > graph.links.size()) { return false; }
        let first = linkAt(graph, x);
        let second = linkAt(graph, y);
        if (first.symbol != second.symbol) { return false; }
        if (first.symbol == parsed.layout) { continue; }
        if (first.symbol < 256) {
            if (first.begin != second.begin) { return false; }
            continue;
        }
        let u = choiceAt(graph, first.choices);
        let v = choiceAt(graph, second.choices);
        if (u.rule != v.rule) { return false; }
        todo.push(u.left);
        todo.push(v.left);
        todo.push(u.right);
        todo.push(v.right);
    }
    return true;
}

// Only report alternatives reachable from the accepted root. Cyclic
// grammars may also leave ambiguous edges on branches that died earlier.
func ambiguityOffset(parsed: ParseResult) -> Int {
    if (!parsed.accepted) { return -1; }
    let pending = makeIndices();
    let seen = bitSet(parsed.graph.links.size());
    pending.push(parsed.root);
    for (let i = 0; i < pending.size(); i++) {
        let id = at(pending, i);
        if (!seen.add(id)) { continue; }
        let edge = linkAt(parsed.graph, id);
        if (edge.symbol == parsed.layout) { continue; }
        let first = choiceAt(parsed.graph, edge.choices);
        let k = edge.choices;
        while (k >= 0) {
            let a = choiceAt(parsed.graph, k);
            if (k != edge.choices && !sameDerivation(parsed, first, a)) { return edge.begin; }
            if (a.left >= 0) { pending.push(a.left); }
            if (a.right >= 0) { pending.push(a.right); }
            k = a.next;
        }
    }
    return -1;
}

func parseBytes(table: ParseTable, text: String) -> ParseResult {
    let rules = table.rules;
    let bySort = makeIndices();
    let nextRule = makeIndices();
    let firstFilter = makeIndices();
    let nextFilter = makeIndices();
    let emptyFilter = LexicalFilter(-1, bitSet(0), "");
    for (let i = 0; i < table.names.size(); i++) {
        bySort.push(-1);
        firstFilter.push(-1);
    }
    for (let i = 0; i < rules.size(); i++) {
        let sort = ruleAt(rules, i).lhs - 256;
        nextRule.push(at(bySort, sort));
        if (i > 0) { bySort.set(sort, i); }
    }
    for (let i = 0; i < table.filters.size(); i++) {
        let filter = table.filters.getOr(i, emptyFilter);
        nextFilter.push(at(firstFilter, filter.symbol - 256));
        firstFilter.set(filter.symbol - 256, i);
    }
    let t = Automaton(rules, makeIndices(), makeIndices(), makeIndices(), makeIndices(),
                      makeIndices(), makeIndices(), table.filters, view(text),
                      bySort, nextRule, firstFilter, nextFilter, emptyFilter);
    t.starts.push(0);
    t.reductionStarts.push(0);
    let initial = makeIndices();
    initial.push(0);
    let g = StackGraph(makeIndices(), makeIndices(), makeIndices(), makeLinks(), makeAlternatives());
    g.offsets.push(0);
    g.states.push(internState(t, initial));
    g.heads.push(-1);
    let base = 0;
    let bytes = view(text);
    for (let pos = 0; pos <= len(text); pos++) {
        // A new predecessor can enable a reduction on an existing node.
        let before = -1;
        while (before != g.links.size()) {
            before = g.links.size();
            for (let node = base; node < g.states.size(); node++) {
                let s = at(g.states, node);
                for (let j = at(t.reductionStarts, s); j < at(t.reductionStarts, s + 1); j++) {
                    reduceRule(t, g, base, node, at(t.reductions, j));
                }
            }
        }
        let next = g.states.size();
        for (let node = base; node < next; node++) {
            if (pos == len(text)) {
                let i = at(g.heads, node);
                while (i >= 0) {
                    let e = linkAt(g, i);
                    if (e.prev == 0 && e.symbol == ruleAt(rules, 0).first) {
                        return ParseResult(true, pos, i, g, table.layout);
                    }
                    i = e.sibling;
                }
            } else {
                let target = transition(t, at(g.states, node), bytes.byteAt(pos));
                connect(g, next, target, node, bytes.byteAt(pos), -1, -1, -1);
            }
        }
        if (next == g.states.size()) { return ParseResult(false, pos, -1, g, table.layout); }
        base = next;
    }
    return ParseResult(false, len(text), -1, g, table.layout);
}
