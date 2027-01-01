import compiler.analysis.dataflow;
import compiler.ir.flow;
import std.bitset;

// Pruned iterated dominance frontier. A local write precedes the only
// possible read in a slot block, so it kills liveness at block entry.
@private func placePhis(blocks: FlowBlocks, parent: FlowQueue, slot: Int, kind: String,
                        code: Instructions, owners: FlowQueue) -> Bool {
    let n = blocks.size();
    let live = bitSet(n);
    let defs = bitSet(n);
    let work = makeFlowQueue();
    for (let i = 0; i < n; i++) {
        let b = blocks.getOr(i, jump(noStore(), -1));
        if (b.write.slot == slot) {
            defs.add(i);
            if (!work.push(i)) { return false; }
        }
    }
    let changed = true;
    while (changed) {
        changed = false;
        for (let i = n - 1; i >= 0; i--) {
            if (defs.contains(i) || live.contains(i)) { continue; }
            let b = blocks.getOr(i, jump(noStore(), -1));
            if (b.operand == slot || live.contains(b.first) || live.contains(b.second)) {
                live.add(i);
                changed = true;
            }
        }
    }
    for (let k = 0; k < work.size(); k++) {
        let d = work.getOr(k, -1);
        for (let i = 1; i < n; i++) {
            if (!live.contains(i) || defs.contains(i)) { continue; }
            if (!inFrontier(blocks, parent, d, i)) { continue; }
            defs.add(i);
            if (!work.push(i) || !owners.push(slot) ||
                !code.push(phiInputsValue(i, kind, makePhiInputs()))) { return false; }
        }
    }
    return true;
}

@private func reachingValue(code: Instructions, owners: FlowQueue, parent: FlowQueue,
                            block: Int, slot: Int) -> Int {
    let p = block;
    while (p >= 0) {
        for (let i = 0; i < code.size(); i++) {
            let item = code.getOr(i, intValue(-1, 0));
            if (owners.getOr(i, -1) == slot && item.block == p) {
                return i;
            }
        }
        p = parent.getOr(p, -1);
    }
    return -1;
}

// Allocate all phi IDs before resolving incoming edges, including backedges.
@private func fillPhis(blocks: FlowBlocks, parent: FlowQueue, owners: FlowQueue,
                       code: Instructions, count: Int) -> FlowCheck {
    for (let i = 0; i < count; i++) {
        let phi = code.getOr(i, intValue(-1, 0));
        let slot = owners.getOr(i, -1);
        let inputs = makePhiInputs();
        for (let p = 0; p < blocks.size(); p++) {
            let pred = blocks.getOr(p, jump(noStore(), -1));
            if (pred.first != phi.block && pred.second != phi.block) { continue; }
            let value = reachingValue(code, owners, parent, p, slot);
            if (value < 0) { return invalidFlow(phi.block, slot, "missing phi input"); }
            if (!inputs.push(PhiInput(p, value))) { return invalidFlow(phi.block, slot, "phi allocation failed"); }
        }
        code.set(i, phiInputsValue(phi.block, phi.kind, inputs));
    }
    return FlowCheck(true, -1, -1, "", blocks.size());
}

func buildSSA(blocks: FlowBlocks, slots: SlotTypes, result: String,
              output: FlowBlocks, code: Instructions) -> FlowCheck {
    if (output.size() != 0 || code.size() != 0) { return invalidFlow(-1, -1, "expected empty output"); }
    let check = verifyFlow(blocks, slots, result);
    if (!check.ok) { return check; }
    if (check.reachable != blocks.size()) { return invalidFlow(-1, -1, "unreachable SSA block"); }
    let parent = makeFlowQueue();
    let owners = makeFlowQueue();
    if (!dominatorTree(blocks, parent)) { return invalidFlow(-1, -1, "cannot build dominator tree"); }
    for (let s = 0; s < slots.size(); s++) {
        if (!placePhis(blocks, parent, s, slots.getOr(s, ""), code, owners)) {
            return invalidFlow(-1, s, "phi allocation failed");
        }
    }
    let count = code.size();
    for (let i = 0; i < blocks.size(); i++) {
        let w = blocks.getOr(i, jump(noStore(), -1)).write;
        if (w.slot < 0) { continue; }
        let inst = intValue(i, w.value);
        if (w.kind == "Bool") { inst = boolValue(i, w.value != 0); }
        if (!code.push(inst) || !owners.push(w.slot)) { return invalidFlow(i, w.slot, "store allocation failed"); }
    }
    let filled = fillPhis(blocks, parent, owners, code, count);
    if (!filled.ok) { return filled; }
    for (let i = 0; i < blocks.size(); i++) {
        let b = blocks.getOr(i, jump(noStore(), -1));
        let value = -1;
        if (b.operand >= 0) { value = reachingValue(code, owners, parent, i, b.operand); }
        if (!output.push(Block(noStore(), b.op, value, b.first, b.second))) {
            return invalidFlow(i, b.operand, "block allocation failed");
        }
    }
    return verifySSA(output, code, result);
}
