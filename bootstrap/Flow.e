import compiler.ir.ssa.Build;
import compiler.ir.flow;
import compiler.analysis.dataflow;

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
    let closures = checkClosures();
    if (closures != 0) { return closures; }
    let memory = checkMemory();
    if (memory != 0) { return memory; }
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
    return checkConversion();
}

func checkConversion() -> Int {
    let slots = makeSlotTypes();
    slots.push("Bool");
    slots.push("Int");
    let blocks = makeFlowBlocks();
    blocks.push(branch(storeBool(0, true), 0, 1, 2));
    blocks.push(jump(storeInt(1, 40), 3));
    blocks.push(jump(storeInt(1, 42), 3));
    blocks.push(returnSlot(noStore(), 1));
    let tree = makeFlowQueue();
    if (!dominatorTree(blocks, tree) || tree.getOr(3, -1) != 0 ||
        !inFrontier(blocks, tree, 1, 3) || inFrontier(blocks, tree, 0, 3)) { return 22; }
    let out = makeFlowBlocks();
    let code = makeInstructions();
    if (!buildSSA(blocks, slots, "Int", out, code).ok || code.size() != 4) { return 23; }
    let phi = code.getOr(out.getOr(3, jump(noStore(), -1)).operand, intValue(-1, 0));
    let a = phi.inputs.getOr(0, PhiInput(-1, -1));
    let b = phi.inputs.getOr(1, PhiInput(-1, -1));
    let first = code.getOr(a.value, intValue(-1, 0));
    let second = code.getOr(b.value, intValue(-1, 0));
    if (phi.op != "phi" || a.predecessor != 1 || b.predecessor != 2 ||
        first.left != 40 || second.left != 42) { return 24; }
    if (!verifyFlow(blocks, slots, "Int").ok) { return 25; }

    // A store at the join kills both incoming definitions.
    blocks.set(3, returnSlot(storeInt(1, 7), 1));
    let dead = makeInstructions();
    if (!buildSSA(blocks, slots, "Int", makeFlowBlocks(), dead).ok || dead.size() != 4) { return 26; }
    blocks.set(0, jump(storeInt(1, 5), 1));
    blocks.set(1, branch(storeBool(0, false), 0, 2, 3));
    blocks.set(2, jump(storeInt(1, 9), 1));
    blocks.set(3, returnSlot(noStore(), 1));
    let loop = makeFlowQueue();
    if (!dominatorTree(blocks, loop) || loop.getOr(3, -1) != 1 ||
        !inFrontier(blocks, loop, 1, 1)) { return 27; }
    let body = makeFlowBlocks();
    let values = makeInstructions();
    if (!buildSSA(blocks, slots, "Int", body, values).ok) { return 28; }
    let carried = values.getOr(body.getOr(3, jump(noStore(), -1)).operand, intValue(-1, 0));
    let back = carried.inputs.getOr(1, PhiInput(-1, -1));
    let update = values.getOr(back.value, intValue(-1, 0));
    if (carried.op != "phi" || carried.block != 1 ||
        carried.inputs.getOr(0, PhiInput(-1, -1)).predecessor != 0 ||
        back.predecessor != 2 || update.left != 9) { return 29; }
    blocks.set(0, jump(noStore(), 1));
    let bad = buildSSA(blocks, slots, "Int", makeFlowBlocks(), makeInstructions());
    if (bad.ok || bad.message != "possibly uninitialized") { return 30; }

    // Only the phi at 4 puts 5 in the iterated frontier of the store at 3.
    blocks.set(0, jump(storeInt(1, 7), 1));
    blocks.set(1, branch(storeBool(0, true), 0, 2, 5));
    blocks.set(2, branch(noStore(), 0, 3, 4));
    blocks.set(3, jump(storeInt(1, 8), 4));
    blocks.push(jump(noStore(), 5));
    blocks.push(returnSlot(noStore(), 1));
    let nested = makeInstructions();
    let merged = makeFlowBlocks();
    if (!buildSSA(blocks, slots, "Int", merged, nested).ok || nested.size() != 5) { return 31; }
    let outer = nested.getOr(merged.getOr(5, jump(noStore(), -1)).operand, intValue(-1, 0));
    let inner = nested.getOr(outer.inputs.getOr(1, PhiInput(-1, -1)).value, intValue(-1, 0));
    if (outer.op != "phi" || outer.block != 5 || inner.op != "phi" || inner.block != 4) { return 32; }
    blocks.set(2, branch(noStore(), 0, 3, 5));
    let wideBody = makeFlowBlocks();
    let wideCode = makeInstructions();
    let wide = buildSSA(blocks, slots, "Int", wideBody, wideCode);
    if (!wide.ok) { return 33; }
    let last = wideBody.getOr(5, jump(noStore(), -1)).operand;
    let join = wideCode.getOr(last, intValue(-1, 0));
    let edges = join.inputs;
    if (edges.size() != 3) { return 34; }
    edges.set(2, edges.getOr(0, PhiInput(-1, -1)));
    if (verifySSA(wideBody, wideCode, "Int").message != "phi predecessor mismatch") { return 35; }
    return 0;
}

func checkClosures() -> Int {
    let blocks = makeFlowBlocks();
    blocks.push(returnValueId(3));
    let signatures = makeSignatures();
    let params = makeSlotTypes();
    params.push("Int");
    params.push("Bool");
    signatures.push(ScalarSignature(7, "Int", params));
    let code = makeInstructions();
    code.push(intValue(0, 42));
    code.push(boolValue(0, true));
    let captures = makeCallArguments();
    captures.push(0);
    let args = makeCallArguments();
    args.push(1);
    code.push(Instruction(0, "Closure", "Fn(Bool,Int)", 7, -1, makePhiInputs(), captures));
    code.push(Instruction(0, "IndirectCall", "Int", 2, -1, makePhiInputs(), args));
    if (!verifyLinkedSSA(blocks, code, "Int", signatures).ok) { return 71; }
    captures.set(0, 1);
    if (verifyLinkedSSA(blocks, code, "Int", signatures).ok) { return 72; }
    captures.set(0, 0);
    args.set(0, 0);
    if (verifyLinkedSSA(blocks, code, "Int", signatures).ok) { return 73; }
    args.set(0, 1);
    code.set(3, Instruction(0, "IndirectCall", "Int", 3, -1, makePhiInputs(), args));
    if (verifyLinkedSSA(blocks, code, "Int", signatures).ok) { return 74; }
    return 0;
}

@private func checkMemory() -> Int {
    let blocks = makeFlowBlocks();
    blocks.push(returnValueId(4));
    let code = makeInstructions();
    code.push(binaryValue(0, "Alloca", "*BI", -1, 0));
    code.push(binaryValue(0, "FieldGEP", "*I", 0, 1));
    code.push(intValue(0, 42));
    code.push(binaryValue(0, "Store", "Void", 1, 2));
    code.push(binaryValue(0, "Load", "Int", 1, -1));
    if (!verifySSA(blocks, code, "Int").ok) { return 101; }
    code.set(1, binaryValue(0, "FieldGEP", "*I", 0, 2));
    if (verifySSA(blocks, code, "Int").message != "invalid field offset") { return 102; }
    code.set(1, binaryValue(0, "FieldGEP", "*B", 0, 0));
    if (verifySSA(blocks, code, "Int").message != "invalid store") { return 103; }
    code.set(1, binaryValue(0, "FieldGEP", "*I", 0, 1));
    code.set(3, binaryValue(0, "Store", "Void", 1, 4));
    if (verifySSA(blocks, code, "Int").message != "unavailable memory operand") { return 104; }
    code.set(3, binaryValue(0, "Store", "Void", 1, 2));
    blocks.set(0, returnValueId(1));
    if (verifySSA(blocks, code, "*I").message != "Pointer results may escape local storage") { return 105; }
    code.set(0, binaryValue(0, "parameter", "*BI", 0, -1));
    if (!verifySSA(blocks, code, "*I").ok) { return 106; }
    code.set(0, binaryValue(0, "Alloca", "*I", -1, 0));
    code.set(1, binaryValue(0, "GEP", "*I", 0, 2));
    if (verifySSA(blocks, code, "*I").message != "unavailable memory operand") { return 107; }
    code.set(1, intValue(0, 0));
    code.set(2, binaryValue(0, "BackGEP", "*I", 0, 1));
    code.set(3, binaryValue(0, "Store", "Void", 2, 1));
    code.set(4, binaryValue(0, "GEP", "*I", 2, 1));
    blocks.set(0, returnValueId(4));
    if (verifySSA(blocks, code, "*I").message != "Pointer results may escape local storage") { return 108; }
    return 0;
}
