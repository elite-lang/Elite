import compiler.typesystem.inference.Shapes;
import std.strings;
import compiler.ir.flow;
import std.bitset;

struct FlowCheck {
    let ok: Bool;
    let block: Int;
    let slot: Int;
    let message: String;
    let reachable: Int;
}

func invalidFlow(id: Int, slot: Int, message: String) -> FlowCheck {
    return FlowCheck(false, id, slot, message, 0);
}

@private func scalar(kind: String) -> Bool {
    return kind == "Array" || kind == "Int" || kind == "Bool";
}

@private func checkBlock(b: Block, slots: SlotTypes, result: String, count: Int) -> String {
    let w = b.write;
    if (w.kind == "") {
        if (w.slot != -1 || w.value != 0) { return "invalid empty store"; }
    } else {
        if (slots.getOr(w.slot, "") != w.kind) { return "invalid store type or slot"; }
        if (w.kind == "Bool" && w.value != 0 && w.value != 1) { return "invalid Bool literal"; }
    }
    if (b.op == "trap") {
        if (b.first != -1 || b.second != -1 || b.operand != -1) { return "invalid trap"; }
        return "";
    }
    if (b.op == "return") {
        if (b.first != -1 || b.second != -1) { return "return has successors"; }
        if (result == "Void") {
            if (b.operand != -1) { return "return type mismatch"; }
            return "";
        }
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
    if (inst.block == 0 || inst.left != -1 || inst.right != -1 || inst.inputs.size() == 0) {
        return false;
    }
    let seen = bitSet(blocks.size());
    for (let i = 0; i < inst.inputs.size(); i++) {
        let p = inst.inputs.getOr(i, PhiInput(-1, -1)).predecessor;
        if (p < 0 || p >= blocks.size() || seen.contains(p)) { return false; }
        let pred = blocks.getOr(p, jump(noStore(), -1));
        if (pred.first != inst.block && pred.second != inst.block) { return false; }
        seen.add(p);
    }
    for (let i = 0; i < blocks.size(); i++) {
        let pred = blocks.getOr(i, jump(noStore(), -1));
        if ((pred.first == inst.block || pred.second == inst.block) && !seen.contains(i)) { return false; }
    }
    return true;
}

struct ScalarSignature {
    let binding: Int;
    let result: String;
    let parameters: SlotTypes;
}
specialize Signatures = std.Vector(ScalarSignature);

func signatureIndex(signatures: Signatures, binding: Int) -> Int {
    let absent = ScalarSignature(-1, "", makeSlotTypes());
    for (let i = 0; i < signatures.size(); i++) {
        let sig = signatures.getOr(i, absent);
        if (sig.binding == binding) { return i; }
    }
    return -1;
}

func flowValueType(kind: String) -> Bool {
    if (scalar(kind) || kind == "Int64" || kind == "String" || kind == "Float") { return true; }
    if (cSignature(kind)) { return true; }
    let parts = fnParts(kind);
    if (parts.size() == 0 || appliedName(parts, "Fn") != kind) { return false; }
    for (let i = 0; i < parts.size(); i++) {
        if (i + 1 == parts.size() && parts.getOr(i, "") == "Void") { continue; }
        if (!flowValueType(parts.getOr(i, "")) && parts.getOr(i, "") != "Float" &&
            !(i + 1 < parts.size() && addressType(parts.getOr(i, "")))) { return false; }
    }
    return true;
}

func addressType(ty: String) -> Bool {
    if (!startsWith(ty, "*") || len(ty) < 2 || len(ty) > 1025) { return false; }
    for (let i = 1; i < len(ty); i++) {
        if (ty[i:i + 1] != "I" && ty[i:i + 1] != "B" && ty[i:i + 1] != "P" && ty[i:i + 1] != "F") { return false; }
    }
    return true;
}

@private func checkInstruction(blocks: FlowBlocks, code: Instructions, types: SlotTypes,
                               id: Int, inst: Instruction, signatures: Signatures, literalCount: Int) -> String {
    if (inst.op == "Slice") {
        if (inst.inputs.size() != 0 || inst.left != -1 || inst.right != -1 ||
            inst.kind != "String" || inst.arguments.size() != 3) { return "invalid slice"; }
        for (let i = 0; i < 3; i++) {
            let arg = inst.arguments.getOr(i, -1);
            let expected = "Int";
            if (i == 0) { expected = "String"; }
            if (!available(blocks, code, arg, inst.block, id) || types.getOr(arg, "") != expected) {
                return "invalid slice operand";
            }
        }
        return "";
    }
    if (inst.op == "Strings") {
        let count = stringCount(inst.kind);
        if (count == 0 || count != inst.arguments.size() || inst.inputs.size() != 0 ||
            inst.left != -1 || inst.right != -1) { return "invalid array shape"; }
        for (let i = 0; i < count; i++) {
            let arg = inst.arguments.getOr(i, -1);
            if (!available(blocks, code, arg, inst.block, id) || types.getOr(arg, "") != "String") {
                return "invalid array element";
            }
        }
        return "";
    }
    if (inst.op == "Pack") {
        let width = tupleWidth(inst.kind);
        if (width == 0 || inst.arguments.size() != width || inst.inputs.size() != 0 ||
            inst.left != -1 || inst.right != -1) { return "invalid tuple operands"; }
        for (let j = 0; j < width; j++) {
            let arg = inst.arguments.getOr(j, -1);
            if (!available(blocks, code, arg, inst.block, id)) { return "tuple field unavailable"; }
            if (types.getOr(arg, "") != tupleElement(inst.kind, j)) { return "tuple field type mismatch"; }
        }
        return "";
    }
    if (inst.op == "Extract") {
        if (inst.inputs.size() != 0 || inst.arguments.size() != 0 ||
            !available(blocks, code, inst.left, inst.block, id)) { return "invalid tuple source"; }
        if (tupleElement(types.getOr(inst.left, ""), inst.right) != inst.kind) { return "invalid tuple projection"; }
        return "";
    }
    let spec = arraySignature(inst.op);
    if (spec != "") {
        if (inst.inputs.size() != 0 || inst.left != -1 || inst.right != -1 ||
            inst.arguments.size() + 1 != len(spec) || inst.kind != arrayKind(spec, 0)) { return "invalid array instruction"; }
        for (let j = 0; j < inst.arguments.size(); j++) {
            let value = inst.arguments.getOr(j, -1);
            if (!available(blocks, code, value, inst.block, id) || types.getOr(value, "") != arrayKind(spec, j + 1)) {
                return "invalid array operand";
            }
        }
        return "";
    }
    if (inst.op == "HeapAlloc") {
        if (!addressType(inst.kind) || inst.arguments.size() != 1) { return "invalid heap allocation"; }
        let count = inst.arguments.getOr(0, -1);
        if (!available(blocks, code, count, inst.block, id) || types.getOr(count, "") != "Int") {
            return "invalid heap allocation size";
        }
        return "";
    }
    if (inst.op == "RecordFree") {
        if (inst.kind != "Int" || inst.arguments.size() != 1) { return "invalid record free"; }
        let ptr = inst.arguments.getOr(0, -1);
        if (!available(blocks, code, ptr, inst.block, id) || !addressType(types.getOr(ptr, ""))) {
            return "invalid record free operand";
        }
        return "";
    }
    if (inst.op == "ArrayLoadPtr" || inst.op == "ArrayStorePtr") {
        if (inst.op == "ArrayLoadPtr" && !addressType(inst.kind) && inst.kind != "Array") {
            return "invalid pointer array load";
        }
        let expected = 2;
        if (inst.op == "ArrayStorePtr") { expected = 3; }
        if (inst.arguments.size() != expected) { return "invalid pointer array access"; }
        let array = inst.arguments.getOr(0, -1);
        let index = inst.arguments.getOr(1, -1);
        if (!available(blocks, code, array, inst.block, id) || types.getOr(array, "") != "Array") {
            return "invalid pointer array";
        }
        if (!available(blocks, code, index, inst.block, id) || types.getOr(index, "") != "Int") {
            return "invalid pointer array index";
        }
        if (inst.op == "ArrayStorePtr") {
            let value = inst.arguments.getOr(2, -1);
            let ty = types.getOr(value, "");
            if (!available(blocks, code, value, inst.block, id) || (!addressType(ty) && ty != "Array")) {
                return "invalid pointer array store";
            }
        }
        return "";
    }
    if (inst.op == "DirectCall" || inst.op == "Closure" || inst.op == "IndirectCall") {
        if (inst.inputs.size() != 0 || inst.right != -1) { return "invalid call operands"; }
        let expected = makeSlotTypes();
        if (inst.op == "IndirectCall") {
            if (!available(blocks, code, inst.left, inst.block, id)) { return "callee unavailable"; }
            let parts = fnParts(types.getOr(inst.left, ""));
            if (parts.size() == 0 || parts.getOr(parts.size() - 1, "") != inst.kind) {
                return "indirect call result type mismatch";
            }
            for (let i = 0; i + 1 < parts.size(); i++) { expected.push(parts.getOr(i, "")); }
        } else {
            let index = signatureIndex(signatures, inst.left);
            if (index < 0) { return "unresolved call target"; }
            let sig = signatures.getOr(index, ScalarSignature(-1, "", makeSlotTypes()));
            if (inst.op == "Closure") {
                // Bound arguments form the leading parameters of the lifted body.
                let remaining = makeTypeParts();
                for (let i = inst.arguments.size(); i < sig.parameters.size(); i++) {
                    remaining.push(sig.parameters.getOr(i, ""));
                }
                remaining.push(sig.result);
                let family = "Fn";
                if (cSignature(inst.kind)) {
                    if (inst.arguments.size() != 0) { return "C callback cannot capture"; }
                    family = "CFn";
                }
                if (appliedName(remaining, family) != inst.kind) { return "closure signature mismatch"; }
            } else if (inst.kind != sig.result) { return "call result type mismatch"; }
            for (let i = 0; i < sig.parameters.size(); i++) {
                if (inst.op == "Closure" && i == inst.arguments.size()) { break; }
                let param = sig.parameters.getOr(i, "");
                if (param == "..." && inst.op == "DirectCall" && i + 1 == sig.parameters.size()) {
                    for (let j = i; j < inst.arguments.size(); j++) {
                        let ty = types.getOr(inst.arguments.getOr(j, -1), "");
                        if (!cScalar(ty) && !cSignature(ty) && ty != "Float") { return "invalid C variadic argument"; }
                        expected.push(ty);
                    }
                } else { expected.push(param); }
            }
        }
        if (inst.arguments.size() != expected.size()) { return "call arity mismatch"; }
        for (let i = 0; i < inst.arguments.size(); i++) {
            let arg = inst.arguments.getOr(i, -1);
            if (!available(blocks, code, arg, inst.block, id)) { return "call argument unavailable"; }
            if (types.getOr(arg, "") != expected.getOr(i, "")) { return "call argument type mismatch"; }
        }
        return "";
    }
    if (inst.arguments.size() != 0) { return "unexpected call arguments"; }
    if (inst.op == "phi") {
        if (!phiEdges(blocks, inst)) { return "phi predecessor mismatch"; }
        for (let i = 0; i < inst.inputs.size(); i++) {
            let edge = inst.inputs.getOr(i, PhiInput(-1, -1));
            if (types.getOr(edge.value, "") != inst.kind) { return "phi type mismatch"; }
            if (!available(blocks, code, edge.value, edge.predecessor, code.size())) {
                return "phi value unavailable on edge";
            }
        }
        return "";
    }
    if (inst.inputs.size() != 0) { return "unexpected predecessor"; }
    if (startsWith(inst.op, "Float")) {
        let input = types.getOr(inst.left, "");
        if (!available(blocks, code, inst.left, inst.block, id)) { return "missing floating operand"; }
        if (inst.op == "FloatLow" || inst.op == "FloatHigh" || inst.op == "FloatToInt") {
            if (input != "Float" || inst.right != -1 || inst.kind != "Int") { return "invalid floating conversion"; }
            return "";
        }
        if (!available(blocks, code, inst.right, inst.block, id) || types.getOr(inst.right, "") != input) {
            return "invalid floating operands";
        }
        if (inst.op == "FloatJoin" && input == "Int" && inst.kind == "Float") { return ""; }
        if (input != "Float") { return "expected floating operands"; }
        let op = inst.op[5:];
        if (inst.kind == "Float" && (op == "Add" || op == "Subtract" || op == "Multiply" || op == "Divide")) { return ""; }
        if (inst.kind == "Bool" && (op == "Equal" || op == "NotEqual" || op == "Less" || op == "LessEqual" ||
            op == "Greater" || op == "GreaterEqual")) { return ""; }
        return "invalid floating operation";
    }
    if (inst.op == "ArrayAddress") {
        if (inst.kind != "*I" || types.getOr(inst.left, "") != "Array" || types.getOr(inst.right, "") != "Int" ||
            !available(blocks, code, inst.left, inst.block, id) ||
            !available(blocks, code, inst.right, inst.block, id)) { return "invalid array address"; }
        return "";
    }
    if (inst.op == "Alloca") {
        if (!addressType(inst.kind) || inst.left != -1 || inst.right != 0) { return "invalid allocation"; }
        return "";
    }
    if (inst.op == "HeapGEP") {
        let ptr = types.getOr(inst.left, "");
        if (!addressType(ptr) || !addressType(inst.kind) || inst.right < 0 ||
            !available(blocks, code, inst.left, inst.block, id)) { return "invalid heap field offset"; }
        return "";
    }
    if (inst.op == "FieldGEP" || inst.op == "Load" || inst.op == "Store" ||
        inst.op == "GEP" || inst.op == "BackGEP" || inst.op == "Distance" || inst.op == "PointerDiff") {
        let ptr = types.getOr(inst.left, "");
        if (!addressType(ptr) || !available(blocks, code, inst.left, inst.block, id)) { return "invalid address"; }
        if (inst.op == "FieldGEP") {
            if (!addressType(inst.kind) || inst.right < 0 || inst.right > len(ptr) - len(inst.kind) ||
                ptr[inst.right + 1:inst.right + len(inst.kind)] != inst.kind[1:len(inst.kind)]) {
                return "invalid field offset";
            }
            return "";
        }
        let leaf = "Int";
        if (ptr == "*B") { leaf = "Bool"; }
        if (inst.op == "Load") {
            if (ptr == "*P") {
                if (inst.right != -1 || (!addressType(inst.kind) && inst.kind != "Array")) { return "invalid load"; }
                return "";
            }
            if (len(ptr) != 2 || inst.right != -1 || inst.kind != leaf) { return "invalid load"; }
            return "";
        }
        if (!available(blocks, code, inst.right, inst.block, id)) { return "unavailable memory operand"; }
        let rhs = types.getOr(inst.right, "");
        if (inst.op == "Store") {
            if (ptr == "*P") {
                if (inst.kind != "Void" || (!addressType(rhs) && rhs != "Array")) { return "invalid store"; }
            } else if (len(ptr) != 2 || inst.kind != "Void" || rhs != leaf) { return "invalid store"; }
        } else if (inst.op == "PointerDiff") {
            if (rhs != ptr || inst.kind != "Int64") { return "invalid pointer difference"; }
        } else if (inst.op == "Distance") {
            if (rhs != ptr || inst.kind != "Int") { return "invalid pointer difference"; }
        } else if (rhs != "Int" || inst.kind != ptr) { return "invalid pointer offset"; }
        return "";
    }
    if (inst.op == "parameter") {
        if (inst.block != 0 || inst.left != id || inst.right != -1) { return "invalid parameter"; }
        return "";
    }
    if (inst.op == "int64") {
        if (inst.kind != "Int64") { return "invalid wide integer"; }
        return "";
    }
    if (inst.op == "Truncate" || inst.op == "Extend" || inst.op == "Count" || inst.op == "Index") {
        let source = types.getOr(inst.left, "");
        if (!available(blocks, code, inst.left, inst.block, id)) { return "unavailable operand"; }
        if (inst.op == "Truncate" && source == "Int64" && inst.kind == "Int" && inst.right == -1) { return ""; }
        if (inst.op == "Extend" && source == "Int" && inst.kind == "Int64" && inst.right == -1) { return ""; }
        if (stringCount(source) > 0) {
            if (inst.op == "Count" && inst.kind == "Int" && inst.right == -1) { return ""; }
            if (inst.op == "Index" && inst.kind == "String" && types.getOr(inst.right, "") == "Int" &&
                available(blocks, code, inst.right, inst.block, id)) { return ""; }
        }
        return "invalid conversion or array operand";
    }
    if (inst.op == "double") {
        if (inst.kind != "Float" || inst.right != -1 || inst.left < 0 || inst.left >= literalCount) {
            return "invalid floating literal";
        }
        return "";
    }
    if (inst.op == "floatLo" || inst.op == "floatHi") {
        if (inst.kind != "Int" || inst.right != -1 || types.getOr(inst.left, "") != "Float") {
            return "invalid float bit split";
        }
        if (!available(blocks, code, inst.left, inst.block, id)) { return "value unavailable at instruction"; }
        return "";
    }
    if (inst.op == "joinFloat") {
        if (inst.kind != "Float" || types.getOr(inst.left, "") != "Int" || types.getOr(inst.right, "") != "Int") {
            return "invalid float bit join";
        }
        if (!available(blocks, code, inst.left, inst.block, id) ||
            !available(blocks, code, inst.right, inst.block, id)) {
            return "value unavailable at instruction";
        }
        return "";
    }
    if (inst.op == "string") {
        if (inst.kind != "String" || inst.right != -1 || inst.left < 0 || inst.left >= literalCount) {
            return "invalid string literal";
        }
        return "";
    }
    if (inst.op == "ByteAt") {
        if (inst.kind != "Int" || types.getOr(inst.left, "") != "String" || types.getOr(inst.right, "") != "Int" ||
            !available(blocks, code, inst.left, inst.block, id) ||
            !available(blocks, code, inst.right, inst.block, id)) { return "invalid string byte index"; }
        return "";
    }
    if (inst.op == "Length") {
        if (inst.kind != "Int" || inst.right != -1 || types.getOr(inst.left, "") != "String" ||
            !available(blocks, code, inst.left, inst.block, id)) { return "invalid string length"; }
        return "";
    }
    if (inst.op == "bool") {
        if (inst.kind != "Bool" || inst.right != -1 || (inst.left != 0 && inst.left != 1)) {
            return "invalid boolean";
        }
        return "";
    }
    if (inst.op == "int") {
        if (inst.kind != "Int" || inst.right != -1) { return "invalid integer"; }
        return "";
    }
    if (inst.op == "null") {
        if (!addressType(inst.kind) || inst.left != -1 || inst.right != -1) { return "invalid null pointer"; }
        return "";
    }
    let unary = unaryScalarType(inst.op);
    if (unary != "") {
        if (inst.op == "Negate" && inst.kind == "Float" && types.getOr(inst.left, "") == "Float" && inst.right == -1) {
            if (!available(blocks, code, inst.left, inst.block, id)) { return "value unavailable at instruction"; }
            return "";
        }
        if (inst.right != -1 || inst.kind != unary || types.getOr(inst.left, "") != unary) {
            return "invalid unary types or operands";
        }
        if (!available(blocks, code, inst.left, inst.block, id)) { return "value unavailable at instruction"; }
        return "";
    }
    let arithmetic = integerBinary(inst.op);
    let comparison = inst.op == "Less" || inst.op == "LessEqual" || inst.op == "Equal" ||
        inst.op == "NotEqual" || inst.op == "Greater" || inst.op == "GreaterEqual";
    let concat = inst.op == "Concat";
    if (!arithmetic && !comparison && !concat) { return "unknown instruction"; }
    let operand = types.getOr(inst.left, "");
    let equality = ((addressType(operand) || operand == "String") && comparison) || (operand == "Bool" && (inst.op == "Equal" || inst.op == "NotEqual"));
    if (arithmetic && operand == "Int64" && inst.op != "Add" && inst.op != "Subtract" && inst.op != "Multiply") { return "unsupported Int64 operator"; }
    if (arithmetic && operand == "Float" && inst.op != "Add" && inst.op != "Subtract" && inst.op != "Multiply" && inst.op != "Divide") { return "unsupported Float operator"; }
    if ((arithmetic && inst.kind != operand) || (comparison && inst.kind != "Bool") ||
        (concat && (operand != "String" || inst.kind != "String")) ||
        (!concat && operand != "Int" && operand != "Int64" && operand != "Float" && !equality) || types.getOr(inst.right, "") != operand) {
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
    return verifyLinkedSSA(blocks, code, result, makeSignatures());
}

// A returned closure can carry a stack address indirectly through another
// closure. Track the same origins across parameters, calls and phi nodes.
func carriesAddress(kind: String) -> Bool {
    if (addressType(kind) || startsWith(kind, "Fn(")) { return true; }
    let width = tupleWidth(kind);
    for (let i = 0; i < width; i++) {
        if (carriesAddress(tupleElement(kind, i))) { return true; }
    }
    return false;
}

// Parameter instructions form the prefix of each body, so the first N bits
// also describe which formal parameters can reach the returned address.
specialize ReturnOrigins = std.Vector(BitSet);

func seedReturns(blocks: FlowBlocks, origins: BitSet) -> Void {
    for (let i = 0; i < blocks.size(); i++) {
        let b = blocks.getOr(i, jump(noStore(), -1));
        if (b.op == "return") { origins.add(b.operand); }
    }
}

// Walk backwards through verified SSA. A standalone check has no callee
// bodies and must consider every address argument a possible origin.
func traceReturns(code: Instructions, origins: BitSet, signatures: Signatures,
                  summaries: ReturnOrigins) -> FlowCheck {
    let changed = true;
    while (changed) {
        changed = false;
        for (let i = code.size() - 1; i >= 0; i--) {
            if (!origins.contains(i)) { continue; }
            let inst = code.getOr(i, intValue(-1, 0));
            if (inst.op == "Alloca") {
                return invalidFlow(inst.block, i, "Pointer results may escape local storage");
            }
            if ((inst.op == "GEP" || inst.op == "BackGEP" || inst.op == "FieldGEP" || inst.op == "Load") && origins.add(inst.left)) { changed = true; }
            if (inst.op == "phi") {
                for (let j = 0; j < inst.inputs.size(); j++) {
                    if (origins.add(inst.inputs.getOr(j, PhiInput(-1, -1)).value)) { changed = true; }
                }
            }
            if (inst.op == "DirectCall" || inst.op == "Closure" || inst.op == "IndirectCall") {
                // A closure retains every bound value. An indirect result may
                // borrow both its target environment and its explicit arguments.
                if (inst.op == "IndirectCall" && origins.add(inst.left)) { changed = true; }
                let target = -1;
                if (inst.op == "DirectCall") { target = signatureIndex(signatures, inst.left); }
                let known = target >= 0 && target < summaries.size();
                let callee = summaries.getOr(target, bitSet(0));
                for (let j = 0; j < inst.arguments.size(); j++) {
                    if (known && !callee.contains(j)) { continue; }
                    let arg = inst.arguments.getOr(j, -1);
                    let actual = code.getOr(arg, intValue(-1, 0));
                    if (carriesAddress(actual.kind) && origins.add(arg)) { changed = true; }
                }
            }
        }
    }
    return FlowCheck(true, -1, -1, "", 0);
}

func verifyLinkedSSA(blocks: FlowBlocks, code: Instructions, result: String, signatures: Signatures, literalCount: Int = 0) -> FlowCheck {
    let check = verifySSAStructure(blocks, code, result, signatures, literalCount);
    if (!check.ok || !carriesAddress(result)) { return check; }
    let origins = bitSet(code.size());
    seedReturns(blocks, origins);
    let borrow = traceReturns(code, origins, signatures, makeReturnOrigins());
    if (!borrow.ok) { return borrow; }
    return check;
}

func verifySSAStructure(blocks: FlowBlocks, code: Instructions, result: String, signatures: Signatures, literalCount: Int = 0) -> FlowCheck {
    if (blocks.size() == 0) { return invalidFlow(-1, -1, "missing entry"); }
    if (result != "Void" && !flowValueType(result) && !addressType(result) && tupleWidth(result) == 0) {
        return invalidFlow(-1, -1, "invalid result type");
    }
    let types = makeSlotTypes();
    let started = bitSet(blocks.size());
    let parameters = true;
    for (let i = 0; i < code.size(); i++) {
        let inst = code.getOr(i, intValue(-1, 0));
        if (inst.block < 0 || inst.block >= blocks.size()) {
            return invalidFlow(inst.block, i, "invalid instruction block");
        }
        if (inst.op == "parameter") {
            if (!parameters) { return invalidFlow(inst.block, i, "late parameter"); }
        } else { parameters = false; }
        if (inst.op == "phi") {
            if (started.contains(inst.block)) { return invalidFlow(inst.block, i, "late phi"); }
        } else { started.add(inst.block); }
        let aggregate = (inst.op == "Pack" || inst.op == "DirectCall") && tupleWidth(inst.kind) > 0;
        let array = (inst.op == "Strings" || inst.op == "phi") && stringCount(inst.kind) > 0;
        let voidCall = (inst.op == "DirectCall" || inst.op == "IndirectCall") && inst.kind == "Void";
        if ((!flowValueType(inst.kind) && !(inst.kind == "Float" && (inst.op == "double" || startsWith(inst.op, "Float"))) && !aggregate && !array && !voidCall && !addressType(inst.kind) && !(inst.op == "Store" && inst.kind == "Void")) ||
            !types.push(inst.kind)) {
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
        let message = checkInstruction(blocks, code, types, i, inst, signatures, literalCount);
        if (message != "") { return invalidFlow(inst.block, i, message); }
    }
    return walk;
}

// For a verified CFG, deleting d disconnects exactly its dominator subtree.
// Strict dominators of a block form a chain. The smallest subtree wins.
func dominatorTree(blocks: FlowBlocks, parent: FlowQueue) -> Bool {
    let n = blocks.size();
    if (n == 0 || parent.size() != 0) { return false; }
    let all = traverse(blocks, -1, -1, bitSet(n));
    if (!all.ok || all.reachable != n) { return false; }
    let sizes = makeFlowQueue();
    for (let i = 0; i < n; i++) {
        if (!parent.push(-1)) { return false; }
    }
    for (let d = 0; d < n; d++) {
        let seen = bitSet(n);
        let walk = traverse(blocks, -1, d, seen);
        let width = n - walk.reachable;
        if (!walk.ok || !sizes.push(width)) { return false; }
        for (let i = 1; i < n; i++) {
            if (i == d || seen.contains(i)) { continue; }
            let prev = parent.getOr(i, -1);
            if (prev < 0 || width < sizes.getOr(prev, 0)) { parent.set(i, d); }
        }
    }
    return true;
}

// Walk each edge's source up to (but excluding) the target's immediate
// dominator. A loop header can be in its own frontier.
func inFrontier(blocks: FlowBlocks, parent: FlowQueue, def: Int, target: Int) -> Bool {
    if (def < 0 || target < 0 || target >= blocks.size()) { return false; }
    let stop = parent.getOr(target, -1);
    for (let i = 0; i < blocks.size(); i++) {
        let b = blocks.getOr(i, jump(noStore(), -1));
        if (b.first != target && b.second != target) { continue; }
        let p = i;
        while (p >= 0 && p != stop) {
            if (p == def) { return true; }
            p = parent.getOr(p, -1);
        }
    }
    return false;
}
