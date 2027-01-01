import compiler.ir.flow;
import compiler.analysis;

func main() -> Int {
    let slots = makeSlotTypes();
    slots.push("Bool");
    slots.push("Int");
    let blocks = makeFlowBlocks();
    if (verifyFlow(blocks, slots, "Int").message != "missing entry") { return 1; }

    blocks.push(branch(storeBool(0, true), 0, 1, 2));
    blocks.push(jump(storeInt(1, 40), 3));
    blocks.push(jump(storeInt(1, 42), 3));
    blocks.push(returnSlot(noStore(), 1));
    let diamond = verifyFlow(blocks, slots, "Int");
    if (!diamond.ok || diamond.reachable != 4) { return 2; }
    blocks.set(2, jump(noStore(), 3));
    let missing = verifyFlow(blocks, slots, "Int");
    if (missing.ok || missing.block != 3 || missing.slot != 1 ||
        missing.message != "possibly uninitialized") { return 3; }

    // The body can run zero times. Its store cannot initialize the exit.
    blocks.set(0, branch(storeBool(0, true), 0, 1, 3));
    blocks.set(1, jump(storeInt(1, 42), 0));
    if (verifyFlow(blocks, slots, "Int").block != 3) { return 4; }
    blocks.set(3, returnSlot(storeInt(1, 42), 1));
    blocks.set(2, returnSlot(noStore(), 1));
    let loop = verifyFlow(blocks, slots, "Int");
    if (!loop.ok || loop.reachable != 3) { return 5; }

    // Dead code must still be structurally well formed.
    blocks.set(2, jump(noStore(), 4));
    if (verifyFlow(blocks, slots, "Int").message != "invalid target") { return 6; }
    blocks.set(2, returnSlot(noStore(), 0));
    if (verifyFlow(blocks, slots, "Int").message != "return type mismatch") { return 7; }
    blocks.set(2, jump(storeInt(0, 1), 0));
    if (verifyFlow(blocks, slots, "Int").message != "invalid store type or slot") { return 8; }
    blocks.set(2, jump(noStore(), 0));
    blocks.set(0, branch(noStore(), 1, 1, 2));
    if (verifyFlow(blocks, slots, "Int").message != "expected Bool condition") { return 9; }
    blocks.set(0, branch(noStore(), 0, 1, 2));
    let unbound = verifyFlow(blocks, slots, "Int");
    if (unbound.ok || unbound.block != 0 || unbound.slot != 0) { return 10; }
    blocks.set(0, branch(storeBool(0, false), 0, 0, 0));
    let cycle = verifyFlow(blocks, slots, "Int");
    if (!cycle.ok || cycle.reachable != 1) { return 11; }
    return checkSSA();
}

func checkSSA() -> Int {
    let blocks = makeFlowBlocks();
    blocks.push(branchValue(2, 1, 2));
    blocks.push(jump(noStore(), 3));
    blocks.push(jump(noStore(), 3));
    blocks.push(returnValueId(5));
    let code = makeInstructions();
    code.push(intValue(0, 1));
    code.push(intValue(0, 41));
    code.push(lessValue(0, 0, 1));
    code.push(addValue(1, 0, 1));
    code.push(intValue(2, 0));
    code.push(phiValue(3, "Int", 1, 3, 2, 4));
    if (!verifySSA(blocks, code, "Int").ok) { return 12; }
    blocks.set(3, returnValueId(3));
    let bad = verifySSA(blocks, code, "Int");
    if (bad.ok || bad.block != 3 || bad.slot != 3) { return 13; }
    blocks.set(3, returnValueId(5));
    code.set(5, phiValue(3, "Int", 1, 4, 2, 3));
    if (verifySSA(blocks, code, "Int").message != "phi value unavailable on edge") { return 14; }
    code.set(5, phiValue(3, "Int", 1, 3, 0, 0));
    if (verifySSA(blocks, code, "Int").message != "phi predecessor mismatch") { return 15; }
    code.set(5, phiValue(3, "Int", 1, 3, 2, 2));
    if (verifySSA(blocks, code, "Int").message != "phi type mismatch") { return 16; }
    code.set(5, addValue(3, 3, 4));
    if (verifySSA(blocks, code, "Int").message != "value unavailable at instruction") { return 17; }

    // i = phi(entry: 1, latch: i + 1), while i < 41.
    blocks.set(0, jump(noStore(), 1));
    blocks.set(1, branchValue(3, 2, 3));
    blocks.set(2, jump(noStore(), 1));
    blocks.set(3, returnValueId(2));
    code.set(2, phiValue(1, "Int", 0, 0, 2, 4));
    code.set(3, lessValue(1, 2, 1));
    code.set(4, addValue(2, 2, 0));
    code.set(5, intValue(2, 5));
    if (!verifySSA(blocks, code, "Int").ok) { return 18; }
    code.set(4, addValue(2, 2, 5));
    if (verifySSA(blocks, code, "Int").message != "value unavailable at instruction") { return 19; }
    code.set(4, addValue(2, 2, 3));
    if (verifySSA(blocks, code, "Int").message != "invalid binary types") { return 20; }
    code.set(4, addValue(2, 2, 0));
    code.set(5, phiValue(1, "Int", 0, 0, 2, 4));
    if (verifySSA(blocks, code, "Int").message != "late phi") { return 21; }
    return 0;
}
