import compiler.parser.grammar.Lower;
import compiler.parser.grammar.Reader;
import std.strings;
import std.bitset;

specialize Ids = std.SharedVector(Int);
specialize IdSet = std.Set(Int);
specialize IntMap = std.Map(Int, Int);
specialize NameIds = std.Map(String, Ids);
specialize NamesToId = std.Map(String, Int);
specialize Kernels = std.Map(Int, IdSet);
specialize Work = std.SharedVector(IdSet);

struct Row {
    let shifts: IntMap;
    let jumps: IntMap;
    let reductions: Ids;
    let accept: Bool;
}
specialize Rows = std.SharedVector(Row);

func rowAt(rows: Rows, i: Int) -> Row {
    if (i < 0 || i >= rows.size()) {
        return Row(makeIntMap(), makeIntMap(), makeIds(), false);
    }
    return rows.handle.items.state.slots[i];
}

struct LR {
    let grammar: SdfTable;
    let rows: Rows;
    let bySort: NameIds;
    let recovery: BitSet;
}

// Each dot position is visited by many closures. Resolve the symbol once.
struct NextSymbol {
    let completedRule: Int;
    let terminal: Bool;
    let targets: Ids;
}
specialize NextSymbols = std.SharedVector(NextSymbol);

struct Items {
    let next: NextSymbols;
    let first: Ids;
    let kernels: Work;
    let numbers: NamesToId;
}

@private func intern(items: Items, kernel: IdSet) -> Int {
    let key = std.Vector(UInt8)();
    for (let i = 0; i < kernel.size(); i++) { key.append(" " + toString(kernel.getOr(i, -1))); }
    let name = key.toString();
    let known = items.numbers.getOr(name, -1);
    if (known >= 0) { return known; }
    let id = items.kernels.size();
    items.numbers.put(name, id);
    items.kernels.push(kernel);
    return id;
}

@private func advance(groups: Kernels, symbol: Int, item: Int) -> Void {
    let kernel = groups.getOr(symbol, makeIdSet());
    if (kernel.size() == 0) { groups.put(symbol, kernel); }
    kernel.add(item + 1);
}

@private func transitions(items: Items, kernels: Kernels) -> IntMap {
    let result = makeIntMap();
    for (let i = 0; i < kernels.size(); i++) {
        let key = kernels.keyOr(i, -1);
        result.put(key, intern(items, kernels.getOr(key, makeIdSet())));
    }
    return result;
}

// Each rule occupies one contiguous interval of dot positions, including
// its completed item. Only the kernel participates in state identity.
@private func buildRow(t: LR, items: Items, kernel: IdSet) -> Row {
    let shifts = makeKernels();
    let jumps = makeKernels();
    let reductions = makeIds();
    let accept = false;
    let pending = makeIds();
    for (let i = 0; i < kernel.size(); i++) { pending.push(kernel.getOr(i, -1)); }
    let expanded = makeIdSet();
    let empty = NextSymbol(-1, false, makeIds());
    while (pending.size() > 0) {
        let index = pending.size() - 1;
        let item = pending.getOr(index, -1);
        pending.removeAt(index);
        let symbol = items.next.getOr(item, empty);
        let targets = symbol.targets;
        if (symbol.terminal) {
            for (let j = 0; j < targets.size(); j++) {
                advance(shifts, targets.getOr(j, -1), item);
            }
        } else if (targets.size() > 0) {
            // Every production of this sort has the same goto kernel. The
            // smallest rule ID preserves the original state numbering.
            let first = targets.getOr(0, -1);
            advance(jumps, first, item);
            if (expanded.add(first)) {
                for (let j = 0; j < targets.size(); j++) {
                    pending.push(items.first.getOr(targets.getOr(j, -1), -1));
                }
            }
        } else if (symbol.completedRule >= 0) {
            let id = symbol.completedRule;
            if (id == 0) { accept = true; }
            else { reductions.push(id); }
        }
    }
    let bytes = transitions(items, shifts);
    let gotos = makeIntMap();
    for (let i = 0; i < jumps.size(); i++) {
        let first = jumps.keyOr(i, -1);
        let dest = intern(items, jumps.getOr(first, makeIdSet()));
        let rule = sdfRuleAt(t.grammar.rules, first);
        let ids = t.bySort.getOr(rule.sort, makeIds());
        for (let j = 0; j < ids.size(); j++) { gotos.put(ids.getOr(j, -1), dest); }
    }
    return Row(bytes, gotos, reductions, accept);
}

func buildLR(grammar: SdfTable, recovery: BitSet) -> LR {
    let t = LR(grammar, makeRows(), makeNameIds(), recovery);
    let items = Items(makeNextSymbols(), makeIds(), makeWork(), makeNamesToId());
    for (let i = 0; i < grammar.rules.size(); i++) {
        let r = sdfRuleAt(grammar.rules, i);
        let ids = t.bySort.getOr(r.sort, makeIds());
        if (ids.size() == 0) { t.bySort.put(r.sort, ids); }
        ids.push(i);
    }
    for (let i = 0; i < grammar.rules.size(); i++) {
        let r = sdfRuleAt(grammar.rules, i);
        items.first.push(items.next.size());
        for (let j = 0; j < r.rhs.size(); j++) {
            let symbol = r.rhs.getOr(j, reference(""));
            if (symbol.sort != "") {
                items.next.push(NextSymbol(-1, false, t.bySort.getOr(symbol.sort, makeIds())));
            } else {
                let bytes = makeIds();
                for (let c = 0; c < 256; c++) {
                    if (symbol.bytes.contains(c)) { bytes.push(c); }
                }
                items.next.push(NextSymbol(-1, true, bytes));
            }
        }
        items.next.push(NextSymbol(i, false, makeIds()));
    }
    let initial = makeIdSet();
    initial.add(0);
    intern(items, initial);
    for (let i = 0; i < items.kernels.size(); i++) {
        t.rows.push(buildRow(t, items, items.kernels.getOr(i, makeIdSet())));
    }
    return t;
}

func dumpLR(t: LR) -> String {
    let out = std.Vector(UInt8)();
    out.append("states " + toString(t.rows.size()));
    for (let i = 0; i < t.rows.size(); i++) {
        let row = rowAt(t.rows, i);
        out.append("\n" + toString(i));
        if (row.accept) { out.append(" accept"); }
        for (let j = 0; j < row.shifts.size(); j++) {
            let c = row.shifts.keyOr(j, -1);
            out.append(" s" + toString(c) + ":" + toString(row.shifts.getOr(c, -1)));
        }
        for (let j = 0; j < row.jumps.size(); j++) {
            let p = row.jumps.keyOr(j, -1);
            out.append(" g" + toString(p) + ":" + toString(row.jumps.getOr(p, -1)));
        }
        for (let j = 0; j < row.reductions.size(); j++) {
            out.append(" r" + toString(row.reductions.getOr(j, -1)));
        }
    }
    return out.toString();
}
