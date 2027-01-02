import compiler.parser.grammar.Reader;
import compiler.parser.grammar.Lower;
import compiler.parser.sglr.Table;
import std.bitset;
import std.strings;

struct Slots {
    let left: IdSet;
    let right: IdSet;
    let prefix: Kernels;
    let suffix: Kernels;
}
specialize Positions = std.Vector(Slots);
struct Filters {
    let positions: Positions;
    let tracked: SdfNames;
    let rejected: SdfNames;
}

func slotsAt(filters: Filters, id: Int) -> Slots {
    if (id < 0 || id >= filters.positions.size()) {
        return Slots(makeIdSet(), makeIdSet(), makeKernels(), makeKernels());
    }
    return filters.positions.state.slots[id].box.value;
}

@private func nullableSorts(t: LR) -> SdfNames {
    let empty = makeSdfNames();
    let previous = -1;
    while (previous != empty.size()) {
        previous = empty.size();
        for (let i = 0; i < t.grammar.rules.size(); i++) {
            if (t.recovery.contains(i)) { continue; }
            let r = sdfRuleAt(t.grammar.rules, i);
            if (empty.contains(r.sort)) { continue; }
            let j = 0;
            while (j < r.rhs.size()) {
                let s = r.rhs.getOr(j, reference(""));
                if (!empty.contains(s.sort)) { break; }
                j++;
            }
            if (j == r.rhs.size()) { empty.add(r.sort); }
        }
    }
    return empty;
}

// Collect the sorts exposed at one boundary, then close the graph through
// injections. A slot is recursive if its child can reach the parent sort.
@private func recursiveSlots(t: LR, f: Filters, empty: SdfNames, left: Bool) -> Void {
    let reach = makeUnitEdges();
    for (let i = 0; i < t.bySort.size(); i++) {
        reach.put(t.bySort.keyOr(i, ""), makeSdfNames());
    }
    for (let pass = 0; pass < 2; pass++) {
        for (let i = 0; i < t.grammar.rules.size(); i++) {
            let r = sdfRuleAt(t.grammar.rules, i);
            if (r.bracket || r.lexical || t.recovery.contains(i)) { continue; }
            let targets = reach.getOr(r.sort, makeSdfNames());
            let slots = slotsAt(f, i);
            for (let j = 0; j < r.rhs.size(); j++) {
                let at = j;
                if (!left) { at = r.rhs.size() - j - 1; }
                let s = r.rhs.getOr(at, reference(""));
                if (s.sort == "") { break; }
                if (pass == 0) { targets.add(s.sort); }
                else {
                    let via = reach.getOr(s.sort, makeSdfNames());
                    if (s.sort == r.sort || via.contains(r.sort)) {
                        if (left) { slots.left.add(at); }
                        else { slots.right.add(at); }
                    }
                }
                if (!empty.contains(s.sort)) { break; }
            }
        }
        if (pass == 1) { break; }
        for (let i = 0; i < reach.size(); i++) {
            let name = reach.keyOr(i, "");
            let via = reach.getOr(name, makeSdfNames());
            for (let j = 0; j < reach.size(); j++) {
                if (i == j) { continue; }
                let from = reach.getOr(reach.keyOr(j, ""), makeSdfNames());
                if (!from.contains(name)) { continue; }
                for (let k = 0; k < via.size(); k++) { from.add(via.getOr(k, "")); }
            }
        }
    }
}

@private func matches(longer: SdfRule, shorter: SdfRule, offset: Int) -> Bool {
    for (let i = 0; i < shorter.rhs.size(); i++) {
        let a = longer.rhs.getOr(offset + i, reference(""));
        let b = shorter.rhs.getOr(i, reference(""));
        if (a.sort != b.sort) { return false; }
        if (a.sort == "") {
            for (let c = 0; c < 256; c++) {
                if (a.bytes.contains(c) != b.bytes.contains(c)) { return false; }
            }
        }
    }
    return true;
}

@private func forbidAt(map: Kernels, slot: Int, id: Int) -> Void {
    let set = map.getOr(slot, makeIdSet());
    if (set.size() == 0) { map.put(slot, set); }
    set.add(id);
}

func prepareFilters(t: LR) -> Filters {
    let f = Filters(makePositions(), makeSdfNames(), makeSdfNames());
    for (let i = 0; i < t.grammar.tighter.size(); i++) {
        let key = view(t.grammar.tighter.getOr(i, ""));
        f.tracked.add(key.subview(key.find(" ") + 1, key.size()).toString());
    }
    for (let i = 0; i < t.grammar.rejected.size(); i++) {
        let key = view(t.grammar.rejected.getOr(i, ""));
        let end = key.find(" ");
        if (end < 0) { end = key.size(); }
        f.rejected.add(key.subview(0, end).toString());
    }
    for (let i = 0; i < t.grammar.rules.size(); i++) {
        let r = sdfRuleAt(t.grammar.rules, i);
        if (r.assoc != "") { f.tracked.add(r.group); }
        f.positions.push(Slots(makeIdSet(), makeIdSet(), makeKernels(), makeKernels()));
    }
    let empty = nullableSorts(t);
    recursiveSlots(t, f, empty, true);
    recursiveSlots(t, f, empty, false);
    // Shorter alternatives compete inside the longer rule (dangling else).
    for (let i = 0; i < t.grammar.rules.size(); i++) {
        let p = sdfRuleAt(t.grammar.rules, i);
        if (p.group == "") { continue; }
        let ids = t.bySort.getOr(p.sort, makeIds());
        let slots = slotsAt(f, i);
        for (let j = 0; j < ids.size(); j++) {
            let id = ids.getOr(j, -1);
            let q = sdfRuleAt(t.grammar.rules, id);
            let offset = p.rhs.size() - q.rhs.size();
            if (offset <= 0 || q.rhs.size() < 2 || !t.grammar.tighter.contains(p.group + " " + q.group)) { continue; }
            let other = slotsAt(f, id);
            if (other.right.size() > 0 && matches(p, q, 0)) { forbidAt(slots.suffix, q.rhs.size() - 1, id); }
            if (other.left.size() > 0 && matches(p, q, offset)) { forbidAt(slots.prefix, offset, id); }
        }
    }
    return f;
}
