import compiler.parser.grammar.Reader;
import compiler.parser.sglr.Table;
import compiler.parser.sglr.Context;
import compiler.parser.grammar.Lower;
import std.strings;
import std.bitset;

specialize Paths = std.Vector(Ids);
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
specialize Forest = std.Vector(Packed);

struct ParseResult {
    let table: LR;
    let offset: Int;
    let roots: Ids;
    let forest: Forest;
}

func nodeAt(forest: Forest, id: Int) -> Packed {
    return forest.getOr(id, Packed(-1, 0, 0, makeIdSet(), makeIdSet(), 0, 0, makePaths()));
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

@private func boundaryKey(set: IdSet) -> String {
    let out = stringBuilder();
    for (let i = 0; i < set.size(); i++) { out.append(" " + toString(set.getOr(i, -1))); }
    return out.toString();
}

@private func samePath(a: Ids, b: Ids) -> Bool {
    if (a.size() != b.size()) { return false; }
    for (let i = 0; i < a.size(); i++) {
        if (a.getOr(i, -1) != b.getOr(i, -1)) { return false; }
    }
    return true;
}

struct Frontier {
    let pos: Int;
    let stacks: IntMap;
    let packed: NamesToId;
}

// Paths run backwards along GSS edges. Boundaries must be part of the
// packing key because a parent can exclude only one of two equal spans.
func pack(t: LR, filters: Filters, forest: Forest, front: Frontier, id: Int, begin: Int,
          path: Ids, budget: Int) -> Int {
    let r = sdfRuleAt(t.grammar.rules, id);
    let slots = slotsAt(filters, id);
    let cost = 0;
    let skipped = 0;
    if (t.recovery.contains(id)) {
        cost = 1;
        if (path.size() > 0) { skipped = 1; }
    }
    let left = makeIdSet();
    let right = makeIdSet();
    let open = !r.lexical && !r.bracket && r.sort != "#root";
    let children = makeIds();
    for (let i = 0; i < path.size(); i++) {
        let index = path.getOr(path.size() - 1 - i, -1);
        if (index < 0) { open = false; right.clear(); continue; }
        let child = nodeAt(forest, index);
        cost += child.cost;
        skipped += child.skipped;
        if (cost > budget) { return -1; }
        if (child.right.size() > 0 && conflict(t, r, child.right, slots.left.contains(i),
            slots.suffix.getOr(i, makeIdSet()), "right")) { return -1; }
        if (child.left.size() > 0 && conflict(t, r, child.left, slots.right.contains(i),
            slots.prefix.getOr(i, makeIdSet()), "left")) { return -1; }
        if (!r.lexical && !r.bracket && r.sort != "#root") {
            let rule = sdfRuleAt(t.grammar.rules, child.rule);
            if (open) { mergeBoundary(left, child.left); }
            if (child.begin != child.end && !startsWith(rule.sort, "#layout.")) {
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
    let key = toString(id) + ":" + toString(begin) + ":" + toString(cost) + ":" + toString(skipped)
        + ":" + boundaryKey(left) + ":" + boundaryKey(right);
    let known = front.packed.getOr(key, -1);
    if (known >= 0) {
        let node = nodeAt(forest, known);
        for (let i = 0; i < node.alternatives.size(); i++) {
            if (samePath(node.alternatives.getOr(i, makeIds()), children)) { return known; }
        }
        node.alternatives.push(children);
        return known;
    }
    let paths = makePaths();
    paths.push(children);
    let result = forest.size();
    front.packed.put(key, result);
    forest.push(Packed(id, begin, front.pos, left, right, cost, skipped, paths));
    return result;
}

// Project only accepted derivations. Ignore layout allocation and empty
// list/option wrappers, retaining lexical spans and production identity.
func ambiguityOffset(parsed: ParseResult) -> Int {
    if (parsed.roots.size() > 1) { return 0; }
    if (parsed.roots.size() == 0) { return -1; }
    let pending = parsed.roots.clone();
    let keys = makeNamesToId();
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
            let path = n.alternatives.getOr(j, makeIds());
            for (let k = 0; k < path.size(); k++) {
                let child = path.getOr(k, -1);
                if (projection.getOr(child, 0) == 0) { pending.push(child); }
            }
        }
        if (pending.size() > top + 1) { continue; }
        let first = "";
        for (let j = 0; j < n.alternatives.size(); j++) {
            let path = n.alternatives.getOr(j, makeIds());
            let key = stringBuilder();
            for (let k = 0; k < path.size(); k++) {
                let value = projection.getOr(path.getOr(k, -1), 0);
                if (value != 1) { key.append(" " + toString(value)); }
            }
            if (j == 0) { first = key.toString(); }
            else if (first != key.toString()) {
                let original = n.alternatives.getOr(0, makeIds());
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
        let name = toString(n.rule);
        if (rule.lexical) { name = name + ":" + toString(n.begin) + ":" + toString(n.end); }
        name = name + first;
        if (!keys.contains(name)) { keys.put(name, keys.size() + 2); }
        projection.set(id, keys.getOr(name, 0));
    }
    return -1;
}

// Negative work items close a constructor. Transparent productions share
// the enclosing comma state. Iteration keeps long lists off the call stack.
func printTree(parsed: ParseResult, text: String) -> String {
    let out = stringBuilder();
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
                out.append(source.subview(n.begin, n.end).toString());
                comma = true;
                continue;
            }
            out.append(rule.ctor + "(");
            pending.push(-1);
            comma = false;
        }
        let path = n.alternatives.getOr(0, makeIds());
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
    let kept = makeForest();
    while (pending.size() > 0) {
        let top = pending.size() - 1;
        let id = pending.getOr(top, -1);
        pending.removeAt(top);
        if (remap.getOr(id, -1) >= 0) { continue; }
        let n = nodeAt(forest, id);
        remap.set(id, kept.size());
        kept.push(n);
        for (let j = 0; j < n.alternatives.size(); j++) {
            let path = n.alternatives.getOr(j, makeIds());
            for (let k = 0; k < path.size(); k++) { pending.push(path.getOr(k, -1)); }
        }
    }
    if (kept.size() == forest.size()) { return forest; }
    for (let i = 0; i < kept.size(); i++) {
        let n = nodeAt(kept, i);
        for (let j = 0; j < n.alternatives.size(); j++) {
            let path = n.alternatives.getOr(j, makeIds());
            for (let k = 0; k < path.size(); k++) {
                path.set(k, remap.getOr(path.getOr(k, -1), -1));
            }
        }
    }
    for (let i = 0; i < roots.size(); i++) { roots.set(i, remap.getOr(roots.getOr(i, -1), -1)); }
    return kept;
}
