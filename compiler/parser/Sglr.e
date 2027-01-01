import std.strings;
import std.bitset;

// Terminals are unsigned bytes. Sort 256 is reserved for the augmented start.
// Binary rules bound the number of GSS edges visited by each reduction.
struct Rule { let lhs: Int; let first: Int; let second: Int; }
specialize Rules = std.Vector(Rule);
specialize Indices = std.Vector(Int);

func ruleAt(rules: Rules, index: Int) -> Rule {
    return rules.getOr(index, Rule(-1, -1, -1));
}

func at(xs: Indices, i: Int) -> Int { return xs.getOr(i, -1); }

@private func includeIndex(xs: Indices, value: Int) -> Bool {
    for (let i = 0; i < xs.size(); i++) {
        if (at(xs, i) == value) { return false; }
    }
    return xs.push(value);
}

// Item 3*r+d denotes rule r with the dot at position d.
@private func afterDot(rules: Rules, item: Int) -> Int {
    let r = ruleAt(rules, item / 3);
    if (item % 3 == 0) { return r.first; }
    if (item % 3 == 1) { return r.second; }
    return -1;
}

specialize FollowSets = std.Map(Int, BitSet);
specialize Rejections = std.Set(String);
struct ParseGuards { let follow: FollowSets; let rejected: Rejections; }

func parseGuards() -> ParseGuards { return ParseGuards(makeFollowSets(), makeRejections()); }

struct Automaton {
    let guards: ParseGuards;
    let input: StringView;
    let rules: Rules;
    let starts: Indices;
    let items: Indices;
    let transitions: Indices;
}

func lessItem(a: Int, b: Int) -> Bool { return a < b; }

@private func internState(t: Automaton, items: Indices) -> Int {
    let expanded = makeIndices();
    for (let i = 0; i < items.size(); i++) {
        let sym = afterDot(t.rules, at(items, i));
        if (sym < 256 || !includeIndex(expanded, sym)) { continue; }
        for (let j = 1; j < t.rules.size(); j++) {
            if (ruleAt(t.rules, j).lhs == sym) { includeIndex(items, j * 3); }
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
    for (let j = 0; j < items.size(); j++) { t.items.push(at(items, j)); }
    t.starts.push(t.items.size());
    return n;
}

// Construct LR(0) goto sets lazily. All completed items remain available
// for reduction even when the same state also permits a shift.
@private func transition(t: Automaton, state: Int, sym: Int) -> Int {
    for (let i = 0; i < t.transitions.size(); i += 3) {
        if (at(t.transitions, i) == state && at(t.transitions, i + 1) == sym) {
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
    t.transitions.push(state);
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

// Test the actual predecessor range before packing a reduction. A rejected
// spelling must not suppress other sorts spanning the same input.
@private func allowed(t: Automaton, g: StackGraph, lhs: Int, prev: Int, node: Int) -> Bool {
    let end = at(g.offsets, node);
    if (t.guards.follow.contains(lhs)) {
        let blocked = t.guards.follow.getOr(lhs, bitSet(0));
        if (blocked.contains(t.input.byteAt(end))) { return false; }
    }
    if (t.guards.rejected.size() == 0) { return true; }
    let spelling = t.input.subview(at(g.offsets, prev), end).toString();
    return !t.guards.rejected.contains(toString(lhs) + ":" + spelling);
}

@private func reduceRule(t: Automaton, g: StackGraph, base: Int, node: Int, id: Int) -> Void {
    let r = ruleAt(t.rules, id);
    if (r.first < 0) {
        if (!allowed(t, g, r.lhs, node, node)) { return; }
        connect(g, base, transition(t, at(g.states, node), r.lhs), node, r.lhs, id, -1, -1);
        return;
    }
    let i = at(g.heads, node);
    while (i >= 0) {
        let a = linkAt(g, i);
        if (r.second < 0 && a.symbol == r.first && allowed(t, g, r.lhs, a.prev, node)) {
            connect(g, base, transition(t, at(g.states, a.prev), r.lhs), a.prev, r.lhs, id, i, -1);
        }
        if (a.symbol == r.second) {
            let j = at(g.heads, a.prev);
            while (j >= 0) {
                let b = linkAt(g, j);
                if (b.symbol == r.first && allowed(t, g, r.lhs, b.prev, node)) {
                    connect(g, base, transition(t, at(g.states, b.prev), r.lhs), b.prev, r.lhs, id, j, i);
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
        let a = choiceAt(parsed.graph, edge.choices);
        if (a.next >= 0) { return edge.begin; }
        if (a.left >= 0) { pending.push(a.left); }
        if (a.right >= 0) { pending.push(a.right); }
    }
    return -1;
}

func parseBytes(rules: Rules, text: String) -> ParseResult {
    return parseGuarded(rules, text, parseGuards());
}

func parseGuarded(rules: Rules, text: String, guards: ParseGuards) -> ParseResult {
    let t = Automaton(guards, view(text), rules, makeIndices(), makeIndices(), makeIndices());
    t.starts.push(0);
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
                for (let j = at(t.starts, s); j < at(t.starts, s + 1); j++) {
                    let item = at(t.items, j);
                    if (item >= 3 && afterDot(rules, item) < 0) {
                        reduceRule(t, g, base, node, item / 3);
                    }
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
                        return ParseResult(true, pos, i, g);
                    }
                    i = e.sibling;
                }
            } else {
                let target = transition(t, at(g.states, node), bytes.byteAt(pos));
                connect(g, next, target, node, bytes.byteAt(pos), -1, -1, -1);
            }
        }
        if (next == g.states.size()) { return ParseResult(false, pos, -1, g); }
        base = next;
    }
    return ParseResult(false, len(text), -1, g);
}
