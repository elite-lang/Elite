import compiler.ir.flow;
import std.bitset;

struct FlowCheck {
    let ok: Bool;
    let block: Int;
    let slot: Int;
    let message: String;
    let reachable: Int;
}

@private func invalidFlow(id: Int, slot: Int, message: String) -> FlowCheck {
    return FlowCheck(false, id, slot, message, 0);
}

@private func scalar(kind: String) -> Bool {
    return kind == "Int" || kind == "Bool";
}

@private func checkBlock(b: Block, slots: SlotTypes, result: String, count: Int) -> String {
    let w = b.write;
    if (w.kind == "") {
        if (w.slot != -1 || w.value != 0) { return "invalid empty store"; }
    } else {
        if (slots.getOr(w.slot, "") != w.kind) { return "invalid store type or slot"; }
        if (w.kind == "Bool" && w.value != 0 && w.value != 1) { return "invalid Bool literal"; }
    }
    if (b.op == "return") {
        if (b.first != -1 || b.second != -1) { return "return has successors"; }
        if (slots.getOr(b.operand, "") != result) { return "return type mismatch"; }
        return "";
    }
    if (b.op != "jump" && b.op != "branch") { return "unknown terminator"; }
    if (b.first < 0 || b.first >= count) { return "invalid target"; }
    if (b.op == "jump") {
        if (b.operand != -1 || b.second != -1) { return "invalid jump"; }
        return "";
    }
    if (b.second < 0 || b.second >= count) { return "invalid target"; }
    if (slots.getOr(b.operand, "") != "Bool") { return "expected Bool condition"; }
    return "";
}

specialize FlowQueue = std.Vector(Int);

// For slot >= 0, follow only paths that have not yet defined the slot.
// A store kills that path before the terminator reads its operand.
// For -1, visit the complete reachable graph, including both branch arms.
@private func traverse(blocks: FlowBlocks, slot: Int, omit: Int, seen: BitSet) -> FlowCheck {
    if (omit == 0) { return FlowCheck(true, -1, -1, "", 0); }
    let queue = makeFlowQueue();
    seen.add(0);
    if (!queue.push(0)) { return invalidFlow(0, slot, "queue overflow"); }
    for (let i = 0; i < queue.size(); i++) {
        let id = queue.getOr(i, -1);
        let b = blocks.getOr(id, jump(noStore(), -1));
        if (slot >= 0) {
            if (b.write.slot == slot) { continue; }
            if (b.operand == slot) { return invalidFlow(id, slot, "possibly uninitialized"); }
        }
        if (b.first >= 0 && b.first != omit && seen.add(b.first) && !queue.push(b.first)) {
            return invalidFlow(id, slot, "queue overflow");
        }
        if (b.second >= 0 && b.second != omit && seen.add(b.second) && !queue.push(b.second)) {
            return invalidFlow(id, slot, "queue overflow");
        }
    }
    return FlowCheck(true, -1, -1, "", queue.size());
}

func verifyFlow(blocks: FlowBlocks, slots: SlotTypes, result: String) -> FlowCheck {
    if (blocks.size() == 0) { return invalidFlow(-1, -1, "missing entry"); }
    if (!scalar(result)) { return invalidFlow(-1, -1, "invalid result type"); }
    for (let i = 0; i < slots.size(); i++) {
        if (!scalar(slots.getOr(i, ""))) { return invalidFlow(-1, i, "invalid slot type"); }
    }
    let used = bitSet(slots.size());
    for (let i = 0; i < blocks.size(); i++) {
        let b = blocks.getOr(i, jump(noStore(), -1));
        let message = checkBlock(b, slots, result, blocks.size());
        if (message != "") { return invalidFlow(i, -1, message); }
        if (b.operand >= 0) { used.add(b.operand); }
    }
    for (let i = 0; i < slots.size(); i++) {
        if (!used.contains(i)) { continue; }
        let check = traverse(blocks, i, -1, bitSet(blocks.size()));
        if (!check.ok) { return check; }
    }
    return traverse(blocks, -1, -1, bitSet(blocks.size()));
}

// On a reachable CFG, a definition dominates a use iff removing its block
// disconnects the use from entry. Phi operands are used at predecessor exits.
@private func available(blocks: FlowBlocks, code: Instructions, value: Int,
                        useBlock: Int, before: Int) -> Bool {
    if (value < 0 || value >= code.size()) { return false; }
    let def = code.getOr(value, intValue(-1, 0));
    if (def.block == useBlock) { return value < before; }
    let seen = bitSet(blocks.size());
    let walk = traverse(blocks, -1, def.block, seen);
    return walk.ok && !seen.contains(useBlock);
}

@private func phiEdges(blocks: FlowBlocks, inst: Instruction) -> Bool {
    if (inst.block == 0 || inst.leftPred == inst.rightPred) { return false; }
    let count = 0;
    for (let i = 0; i < blocks.size(); i++) {
        let pred = blocks.getOr(i, jump(noStore(), -1));
        if (pred.first == inst.block || pred.second == inst.block) {
            if (i != inst.leftPred && i != inst.rightPred) { return false; }
            count++;
        }
    }
    return count == 2;
}

@private func checkInstruction(blocks: FlowBlocks, code: Instructions, types: SlotTypes,
                               id: Int, inst: Instruction) -> String {
    if (inst.op == "phi") {
        if (!phiEdges(blocks, inst)) { return "phi predecessor mismatch"; }
        if (types.getOr(inst.left, "") != inst.kind || types.getOr(inst.right, "") != inst.kind) {
            return "phi type mismatch";
        }
        if (!available(blocks, code, inst.left, inst.leftPred, code.size()) ||
            !available(blocks, code, inst.right, inst.rightPred, code.size())) {
            return "phi value unavailable on edge";
        }
        return "";
    }
    if (inst.leftPred != -1 || inst.rightPred != -1) { return "unexpected predecessor"; }
    if (inst.op == "int") {
        if (inst.kind != "Int" || inst.right != -1) { return "invalid integer"; }
        return "";
    }
    if (inst.op != "add" && inst.op != "less") { return "unknown instruction"; }
    if ((inst.op == "add" && inst.kind != "Int") || (inst.op == "less" && inst.kind != "Bool") ||
        types.getOr(inst.left, "") != "Int" || types.getOr(inst.right, "") != "Int") {
        return "invalid binary types";
    }
    if (!available(blocks, code, inst.left, inst.block, id) ||
        !available(blocks, code, inst.right, inst.block, id)) {
        return "value unavailable at instruction";
    }
    return "";
}

// SSA and mutable slots use the same terminators but disjoint operand spaces.
// In SSA mode FlowCheck.slot identifies the offending value ID.
func verifySSA(blocks: FlowBlocks, code: Instructions, result: String) -> FlowCheck {
    if (blocks.size() == 0) { return invalidFlow(-1, -1, "missing entry"); }
    if (!scalar(result)) { return invalidFlow(-1, -1, "invalid result type"); }
    let types = makeSlotTypes();
    let started = bitSet(blocks.size());
    for (let i = 0; i < code.size(); i++) {
        let inst = code.getOr(i, intValue(-1, 0));
        if (inst.block < 0 || inst.block >= blocks.size()) {
            return invalidFlow(inst.block, i, "invalid instruction block");
        }
        if (inst.op == "phi") {
            if (started.contains(inst.block)) { return invalidFlow(inst.block, i, "late phi"); }
        } else { started.add(inst.block); }
        if (!scalar(inst.kind) || !types.push(inst.kind)) {
            return invalidFlow(inst.block, i, "invalid value type");
        }
    }
    for (let i = 0; i < blocks.size(); i++) {
        let b = blocks.getOr(i, jump(noStore(), -1));
        if (b.write.kind != "") { return invalidFlow(i, -1, "slot store in SSA"); }
        let message = checkBlock(b, types, result, blocks.size());
        if (message != "") { return invalidFlow(i, b.operand, message); }
    }
    let live = bitSet(blocks.size());
    let walk = traverse(blocks, -1, -1, live);
    if (!walk.ok) { return walk; }
    for (let i = 0; i < blocks.size(); i++) {
        if (!live.contains(i)) { return invalidFlow(i, -1, "unreachable SSA block"); }
        let b = blocks.getOr(i, jump(noStore(), -1));
        if (b.operand >= 0 && !available(blocks, code, b.operand, i, code.size())) {
            return invalidFlow(i, b.operand, "value unavailable at terminator");
        }
    }
    for (let i = 0; i < code.size(); i++) {
        let inst = code.getOr(i, intValue(-1, 0));
        let message = checkInstruction(blocks, code, types, i, inst);
        if (message != "") { return invalidFlow(inst.block, i, message); }
    }
    return walk;
}
