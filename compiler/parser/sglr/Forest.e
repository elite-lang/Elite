import compiler.parser.grammar.Reader;
import compiler.parser.sglr.Table;
import compiler.parser.sglr.Context;
import compiler.parser.grammar.Lower;
import std.strings;
import std.bitset;

specialize Paths = std.SharedVector(Ids);
struct Packed {
    let rule: Int;
    let begin: Int;
    let end: Int;
    let left: IdSet;
    let right: IdSet;
    let cost: Int;
    let skipped: Int;
    let alternatives: Paths;
}
specialize Forest = std.SharedVector(Packed);

struct ParseResult {
    let table: LR;
    let offset: Int;
    let roots: Ids;
    let forest: Forest;
}

func nodeAt(forest: Forest, id: Int) -> Packed {
    if (id < 0 || id >= forest.size()) {
        return Packed(-1, 0, 0, makeIdSet(), makeIdSet(), 0, 0, makePaths());
    }
    return forest.handle.items.state.slots[id];
}

@private func mergeBoundary(target: IdSet, source: IdSet) -> Void {
    for (let i = 0; i < source.size(); i++) { target.add(source.getOr(i, -1)); }
}

@private func conflict(t: LR, parent: SdfRule, boundary: IdSet, recursive: Bool, blocked: IdSet, assoc: String) -> Bool {
    for (let j = 0; j < boundary.size(); j++) {
        let id = boundary.getOr(j, -1);
        if (blocked.contains(id)) { return true; }
        if (!recursive) { continue; }
        let child = sdfRuleAt(t.grammar.rules, id);
        if (t.grammar.tighter.contains(parent.group + " " + child.group)) { return true; }
        if (parent.group == child.group && (parent.assoc == "non-assoc" || parent.assoc == assoc)) { return true; }
    }
    return false;
}

@private func sameBoundary(a: IdSet, b: IdSet) -> Bool {
    if (a.size() != b.size()) { return false; }
    for (let i = 0; i < a.size(); i++) {
        if (a.getOr(i, -1) != b.getOr(i, -1)) { return false; }
    }
    return true;
}

@private func samePath(a: Ids, b: Ids) -> Bool {
    if (a.size() != b.size()) { return false; }
    for (let i = 0; i < a.size(); i++) {
        if (a.getOr(i, -1) != b.getOr(i, -1)) { return false; }
    }
    return true;
}

specialize PackNodes = std.SharedVector(Int);
specialize PackBegins = std.Map(Int, PackNodes);
specialize PackRules = std.Map(Int, PackBegins);

struct Frontier {
    let pos: Int;
    let stacks: IntMap;
    let packed: PackRules;
    let spareBegins: PackBegins;
    let spareNodes: PackNodes;
    let scratchLeft: IdSet;
    let scratchRight: IdSet;
    let scratchEmpty: IdSet;
    let scratchChildren: Ids;
}

func makeFrontier(pos: Int) -> Frontier {
    return Frontier(pos, makeIntMap(), makePackRules(), makePackBegins(), makePackNodes(),
                    makeIdSet(), makeIdSet(), makeIdSet(), makeIds());
}

@private func packedBucket(front: Frontier, id: Int, begin: Int) -> PackNodes {
    if (!front.packed.contains(id)) { return front.spareNodes; }
    let begins = front.packed.getOr(id, front.spareBegins);
    if (!begins.contains(begin)) { return front.spareNodes; }
    return begins.getOr(begin, front.spareNodes);
}

@private func findPacked(forest: Forest, front: Frontier, id: Int, begin: Int,
                         cost: Int, skipped: Int, left: IdSet, right: IdSet) -> Int {
    let nodes = packedBucket(front, id, begin);
    for (let i = 0; i < nodes.size(); i++) {
        let known = nodes.getOr(i, -1);
        let node = forest.handle.items.state.slots[known];
        if (node.cost == cost && node.skipped == skipped &&
            sameBoundary(node.left, left) && sameBoundary(node.right, right)) {
            return known;
        }
    }
    return -1;
}

@private func rememberPacked(front: Frontier, id: Int, begin: Int, node: Int) -> Void {
    if (!front.packed.contains(id)) { front.packed.put(id, makePackBegins()); }
    let begins = front.packed.getOr(id, front.spareBegins);
    if (!begins.contains(begin)) { begins.put(begin, makePackNodes()); }
    begins.getOr(begin, front.spareNodes).push(node);
}

// Published boundaries are read-only. Only nonempty scratch sets need
// a private snapshot before the next reduction clears them.
@private func freezeBoundary(boundary: IdSet, empty: IdSet) -> IdSet {
    if (boundary.size() == 0) { return empty; }
    return boundary.clone();
}

// Paths run backwards along GSS edges. Boundaries must be part of the
// packing key because a parent can exclude only one of two equal spans.
func pack(t: LR, filters: Filters, forest: Forest, front: Frontier, id: Int, r: SdfRule,
          begin: Int, path: Ids, budget: Int) -> Int {
    let slots = slotsAt(filters, id);
    let cost = 0;
    let skipped = 0;
    if (t.recovery.contains(id)) {
        cost = 1;
        if (path.size() > 0) { skipped = 1; }
    }
    let left = front.scratchLeft;
    let right = front.scratchRight;
    let empty = front.scratchEmpty;
    left.clear();
    right.clear();
    front.scratchChildren.clear();
    let open = !r.lexical && !r.bracket && r.sort != "#root";
    let children = front.scratchChildren;
    for (let i = 0; i < path.size(); i++) {
        let index = path.getOr(path.size() - 1 - i, -1);
        if (index < 0) { open = false; right.clear(); continue; }
        let child = nodeAt(forest, index);
        cost += child.cost;
        skipped += child.skipped;
        if (cost > budget) { return -1; }
        let suffix = empty;
        if (slots.suffix.contains(i)) { suffix = slots.suffix.getOr(i, empty); }
        let prefix = empty;
        if (slots.prefix.contains(i)) { prefix = slots.prefix.getOr(i, empty); }
        if (child.right.size() > 0 && conflict(t, r, child.right, slots.left.contains(i),
            suffix, "right")) { return -1; }
        if (child.left.size() > 0 && conflict(t, r, child.left, slots.right.contains(i),
            prefix, "left")) { return -1; }
        if (!r.lexical && !r.bracket && r.sort != "#root") {
            if (open) { mergeBoundary(left, child.left); }
            if (child.begin != child.end && !startsWith(t.grammar.rules.handle.items.state.slots[child.rule].sort, "#layout.")) {
                open = false;
                right.clear();
            }
            mergeBoundary(right, child.right);
        }
        children.push(index);
    }
    if (cost > budget) { return -1; }
    if (filters.tracked.contains(r.group)) {
        let closed = !r.bracket && slots.left.size() == 0 && slots.right.size() == 0;
        if (closed || slots.left.size() > 0) { left.add(id); }
        if (closed || slots.right.size() > 0) { right.add(id); }
    }
    let known = findPacked(forest, front, id, begin, cost, skipped, left, right);
    if (known >= 0) {
        let node = nodeAt(forest, known);
        for (let i = 0; i < node.alternatives.size(); i++) {
            if (samePath(node.alternatives.handle.items.state.slots[i], children)) { return known; }
        }
        node.alternatives.push(children.clone());
        return known;
    }
    let paths = makePaths();
    paths.push(children.clone());
    let result = forest.size();
    rememberPacked(front, id, begin, result);
    forest.push(Packed(id, begin, front.pos, freezeBoundary(left, empty),
                       freezeBoundary(right, empty), cost, skipped, paths));
    return result;
}

specialize TrieNext = std.Map(Int, Int);
struct TrieNode { let next: TrieNext; let mark: Int; }
specialize TrieNodes = std.SharedVector(TrieNode);

@private func sameIds(a: Ids, b: Ids) -> Bool {
    if (a.size() != b.size()) { return false; }
    for (let i = 0; i < a.size(); i++) {
        if (a.getOr(i, -1) != b.getOr(i, -1)) { return false; }
    }
    return true;
}

@private func projectedPath(path: Ids, projection: Ids) -> Ids {
    let out = makeIds();
    for (let k = 0; k < path.size(); k++) {
        let value = projection.getOr(path.getOr(k, -1), 0);
        if (value != 1) { out.push(value); }
    }
    return out;
}

@private func trieStep(nodes: TrieNodes, at: Int, symbol: Int) -> Int {
    let node = nodes.handle.items.state.slots[at];
    if (node.next.contains(symbol)) { return node.next.getOr(symbol, -1); }
    let created = nodes.size();
    nodes.push(TrieNode(makeTrieNext(), 0));
    node.next.put(symbol, created);
    return created;
}

@private func internProjection(nodes: TrieNodes, rule: Int, lexical: Bool,
                               begin: Int, end: Int, parts: Ids, nextId: Ids) -> Int {
    let at = 0;
    at = trieStep(nodes, at, rule);
    if (lexical) {
        at = trieStep(nodes, at, begin);
        at = trieStep(nodes, at, end);
    }
    for (let i = 0; i < parts.size(); i++) {
        at = trieStep(nodes, at, parts.getOr(i, -1));
    }
    let node = nodes.handle.items.state.slots[at];
    if (node.mark != 0) { return node.mark; }
    let mark = nextId.getOr(0, 2);
    nodes.set(at, TrieNode(node.next, mark));
    nextId.set(0, mark + 1);
    return mark;
}

// Project only accepted derivations. Ignore layout allocation and empty
// list/option wrappers, retaining lexical spans and production identity.
func ambiguityOffset(parsed: ParseResult) -> Int {
    if (parsed.roots.size() > 1) { return 0; }
    if (parsed.roots.size() == 0) { return -1; }
    let pending = parsed.roots.clone();
    let nodes = makeTrieNodes();
    let nextId = makeIds();
    nodes.push(TrieNode(makeTrieNext(), 0));
    nextId.push(2);
    let projection = makeIds();
    for (let i = 0; i < parsed.forest.size(); i++) { projection.push(0); }
    while (pending.size() > 0) {
        let top = pending.size() - 1;
        let id = pending.getOr(top, -1);
        if (projection.getOr(id, 0) > 0) { pending.removeAt(top); continue; }
        let n = nodeAt(parsed.forest, id);
        let rule = sdfRuleAt(parsed.table.grammar.rules, n.rule);
        if (startsWith(rule.sort, "#layout.") || (n.begin == n.end &&
            (startsWith(rule.sort, "#repeat.") || startsWith(rule.sort, "#punct.")))) {
            projection.set(id, 1);
            continue;
        }
        for (let j = 0; j < n.alternatives.size(); j++) {
            let path = n.alternatives.handle.items.state.slots[j];
            for (let k = 0; k < path.size(); k++) {
                let child = path.getOr(k, -1);
                if (projection.getOr(child, 0) == 0) { pending.push(child); }
            }
        }
        if (pending.size() > top + 1) { continue; }
        let first = makeIds();
        for (let j = 0; j < n.alternatives.size(); j++) {
            let path = n.alternatives.handle.items.state.slots[j];
            let parts = projectedPath(path, projection);
            if (j == 0) { first = parts; }
            else if (!sameIds(first, parts)) {
                let original = n.alternatives.handle.items.state.slots[0];
                for (let k = 0; k < path.size() && k < original.size(); k++) {
                    let a = original.getOr(k, -1);
                    if (projection.getOr(a, 0) != projection.getOr(path.getOr(k, -1), 0)) {
                        let child = nodeAt(parsed.forest, a);
                        return child.begin;
                    }
                }
                return 0;
            }
        }
        projection.set(id, internProjection(nodes, n.rule, rule.lexical, n.begin, n.end, first, nextId));
    }
    return -1;
}

// Negative work items close a constructor. Transparent productions share
// the enclosing comma state. Iteration keeps long lists off the call stack.
func printTree(parsed: ParseResult, text: String) -> String {
    let out = std.Vector(UInt8)();
    let pending = parsed.roots.clone();
    let comma = false;
    let source = view(text);
    while (pending.size() > 0) {
        let top = pending.size() - 1;
        let id = pending.getOr(top, -1);
        pending.removeAt(top);
        if (id < 0) { out.append(")"); comma = true; continue; }
        let n = nodeAt(parsed.forest, id);
        let rule = sdfRuleAt(parsed.table.grammar.rules, n.rule);
        if (startsWith(rule.sort, "#layout.")) { continue; }
        if (rule.lexical || rule.ctor != "") {
            if (comma) { out.append(", "); }
            if (rule.lexical) {
                out.append(source[n.begin:n.end].toString());
                comma = true;
                continue;
            }
            out.append(rule.ctor + "(");
            pending.push(-1);
            comma = false;
        }
        if (n.alternatives.size() == 0) { continue; }
        let path = n.alternatives.handle.items.state.slots[0];
        for (let i = path.size() - 1; i >= 0; i--) { pending.push(path.getOr(i, -1)); }
    }
    return out.toString();
}

// A stack can die after producing many valid prefixes. Mark all equally
// ranked roots before remapping, so shared alternatives survive exactly once.
func retainReachable(forest: Forest, roots: Ids) -> Forest {
    let pending = roots.clone();
    let remap = makeIds();
    for (let i = 0; i < forest.size(); i++) { remap.push(-1); }
    // Collect only indices until we know whether any nodes need pruning.
    let order = makeIds();
    while (pending.size() > 0) {
        let top = pending.size() - 1;
        let id = pending.getOr(top, -1);
        pending.removeAt(top);
        if (remap.getOr(id, -1) >= 0) { continue; }
        remap.set(id, order.size());
        order.push(id);
        let paths = forest.handle.items.state.slots[id].alternatives;
        for (let j = 0; j < paths.size(); j++) {
            let path = paths.handle.items.state.slots[j];
            for (let k = 0; k < path.size(); k++) { pending.push(path.getOr(k, -1)); }
        }
    }
    if (order.size() == forest.size()) { return forest; }
    let kept = makeForest();
    kept.handle.items.reserve(order.size());
    for (let i = 0; i < order.size(); i++) {
        let n = nodeAt(forest, order.getOr(i, -1));
        kept.push(n);
        for (let j = 0; j < n.alternatives.size(); j++) {
            let path = n.alternatives.handle.items.state.slots[j];
            for (let k = 0; k < path.size(); k++) {
                path.set(k, remap.getOr(path.getOr(k, -1), -1));
            }
        }
    }
    for (let i = 0; i < roots.size(); i++) { roots.set(i, remap.getOr(roots.getOr(i, -1), -1)); }
    return kept;
}
