import compiler.parser.grammar.Reader;
import compiler.parser.grammar.Lower;
import compiler.parser.sglr.Table;
import compiler.parser.sglr.Context;
import compiler.parser.sglr.Forest;
import std.strings;
import std.bitset;

struct StackEdge { let prev: Int; let node: Int; }
specialize Edges = std.SharedVector(StackEdge);
struct StackTop { let state: Int; let pos: Int; let edges: Edges; }
specialize StackNodes = std.SharedVector(StackTop);

// A module absent from scopes is active everywhere. Multiple half-open
// ranges for the same module are alternatives, never a combined span.
struct SyntaxRange { let name: String; let begin: Int; let end: Int; }
specialize SyntaxScopes = std.SharedVector(SyntaxRange);

@private func inScope(scopes: SyntaxScopes, name: String, begin: Int, end: Int) -> Bool {
    let limited = false;
    for (let i = 0; i < scopes.size(); i++) {
        let range = scopes.getOr(i, SyntaxRange("", 0, 0));
        if (range.name == name) {
            if (range.begin <= begin && end <= range.end) { return true; }
            limited = true;
        }
    }
    return !limited;
}

specialize FollowMap = std.Map(String, BitSet);

struct Machine {
    let scopes: SyntaxScopes;
    let table: LR;
    let filters: Filters;
    let stacks: StackNodes;
    let forest: Forest;
    let budget: Int;
    let follow: FollowMap;
    let spareFollow: BitSet;
}

@private func buildFollow(forbidden: SdfNames) -> FollowMap {
    let follow = makeFollowMap();
    for (let i = 0; i < forbidden.size(); i++) {
        let key = forbidden.getOr(i, "");
        let cut = -1;
        let text = view(key);
        for (let j = 0; j < len(text); j++) {
            if (Int(text[j]) == 32) { cut = j; }
        }
        if (cut < 0) { continue; }
        let parsed = parseInt(key[cut + 1:len(key)]);
        if (!parsed.ok || parsed.value < 0 || parsed.value > 255) { continue; }
        let sort = key[0:cut];
        let bits = bitSet(256);
        if (follow.contains(sort)) { bits = follow.getOr(sort, bits); }
        else { follow.put(sort, bits); }
        add(bits, parsed.value);
    }
    return follow;
}

@private func stackAt(m: Machine, index: Int) -> StackTop {
    if (index < 0 || index >= m.stacks.size()) {
        return StackTop(-1, -1, makeEdges());
    }
    return m.stacks.handle.items.state.slots[index];
}

@private func connect(m: Machine, front: Frontier, state: Int, prev: Int, node: Int) -> Bool {
    let index = front.stacks.getOr(state, -1);
    if (index < 0) {
        index = m.stacks.size();
        front.stacks.put(state, index);
        m.stacks.push(StackTop(state, front.pos, makeEdges()));
    }
    let top = stackAt(m, index);
    let i = 0;
    while (i < top.edges.size()) {
        let edge = top.edges.handle.items.state.slots[i];
        if (edge.prev == prev && edge.node == node) { return false; }
        if (edge.prev > prev || (edge.prev == prev && edge.node > node)) { break; }
        i++;
    }
    top.edges.insert(i, StackEdge(prev, node));
    return true;
}

@private func reducePath(m: Machine, input: Slice(UInt8), front: Frontier, id: Int, r: SdfRule, top: Int, path: Ids) -> Bool {
    let stack = stackAt(m, top);
    if (path.size() < r.rhs.size()) {
        let changed = false;
        // New edges may arrive during a nullable reduction. The outer fixed
        // point revisits this stack even if an insertion precedes our cursor.
        for (let i = 0; i < stack.edges.size(); i++) {
            let edge = stack.edges.handle.items.state.slots[i];
            path.push(edge.node);
            if (reducePath(m, input, front, id, r, edge.prev, path)) { changed = true; }
            path.removeAt(path.size() - 1);
        }
        return changed;
    }
    if (!inScope(m.scopes, r.loc.moduleName, stack.pos, front.pos)) { return false; }
    let row = rowAt(m.table.rows, stack.state);
    let target = row.jumps.getOr(id, -1);
    if (target < 0) { return false; }
    if (m.filters.rejected.contains(r.sort)) {
        let key = std.Vector(UInt8)();
        key.append(r.sort);
        for (let j = stack.pos; j < front.pos; j++) { key.append(" " + toString(input.byteAt(j))); }
        if (m.table.grammar.rejected.contains(key.toString())) { return false; }
    }
    let node = pack(m.table, m.filters, m.forest, front, id, stack.pos, path, m.budget);
    return node >= 0 && connect(m, front, target, top, node);
}

@private func saturate(m: Machine, input: Slice(UInt8), front: Frontier, byte: Int) -> Void {
    let path = makeIds();
    let changed = true;
    while (changed) {
        changed = false;
        for (let i = 0; i < front.stacks.size(); i++) {
            let state = front.stacks.keyOr(i, -1);
            let top = front.stacks.getOr(state, -1);
            let row = rowAt(m.table.rows, state);
            for (let j = 0; j < row.reductions.size(); j++) {
                let id = row.reductions.getOr(j, -1);
                let r = sdfRuleAt(m.table.grammar.rules, id);
                if (byte >= 0 && m.follow.contains(r.sort) && contains(m.follow.getOr(r.sort, m.spareFollow), byte)) { continue; }
                if (reducePath(m, input, front, id, r, top, path)) { changed = true; }
            }
        }
    }
}

@private func bestRoots(m: Machine, front: Frontier) -> Ids {
    let roots = makeIds();
    let cost = -1;
    let skipped = -1;
    for (let i = 0; i < front.stacks.size(); i++) {
        let state = front.stacks.keyOr(i, -1);
        let row = rowAt(m.table.rows, state);
        if (!row.accept) { continue; }
        let top = stackAt(m, front.stacks.getOr(state, -1));
        for (let j = 0; j < top.edges.size(); j++) {
            let edge = top.edges.handle.items.state.slots[j];
            if (edge.prev != 0) { continue; }
            let n = nodeAt(m.forest, edge.node);
            if (cost < 0 || n.cost < cost || (n.cost == cost && n.skipped < skipped)) {
                roots.clear();
                cost = n.cost;
                skipped = n.skipped;
            }
            if (n.cost == cost && n.skipped == skipped) { roots.push(edge.node); }
        }
    }
    return roots;
}

func runSglr(t: LR, text: String, budget: Int, scopes: SyntaxScopes) -> ParseResult {
    let input = view(text);
    let m = Machine(scopes, t, prepareFilters(t), makeStackNodes(), makeForest(), budget,
                    buildFollow(t.grammar.forbidden), bitSet(0));
    let active = makeFrontier(0);
    active.stacks.put(0, 0);
    m.stacks.push(StackTop(0, 0, makeEdges()));
    for (let pos = 0; pos <= len(text); pos++) {
        let byte = input.byteAt(pos);
        saturate(m, input, active, byte);
        if (pos == len(text)) {
            let roots = bestRoots(m, active);
            if (roots.size() > 0) {
                let kept = retainReachable(m.forest, roots);
                return ParseResult(t, pos, roots, kept);
            }
        }
        let next = makeFrontier(pos + 1);
        for (let i = 0; i < active.stacks.size(); i++) {
            let state = active.stacks.keyOr(i, -1);
            let row = rowAt(t.rows, state);
            let target = row.shifts.getOr(byte, -1);
            if (target >= 0) { connect(m, next, target, active.stacks.getOr(state, -1), -1); }
        }
        if (next.stacks.size() == 0) { return ParseResult(t, pos, makeIds(), makeForest()); }
        active = next;
    }
    return ParseResult(t, len(text), makeIds(), makeForest());
}
