// Textual LLVM IR for verified B8 programs. Numeric binding IDs keep overloads and files distinct.
import compiler.analysis;
import compiler.ir.flow;
import compiler.ir.lowering;
import std.strings;

@private func llvmType(kind: String) -> String {
    if (startsWith(kind, "*")) { return "ptr"; }
    if (kind == "Bool") { return "i1"; }
    let width = tupleWidth(kind);
    if (width == 0) { return "i32"; }
    let text = stringBuilder();
    text.append("{ ");
    for (let i = 0; i < width; i++) {
        if (i > 0) { text.append(", "); }
        if (tupleElement(kind, i) == "Bool") { text.append("i1"); }
        else { text.append("i32"); }
    }
    text.append(" }");
    return toString(text);
}

@private func symbol(binding: Int, entry: Int) -> String {
    if (binding == entry) { return "@main"; }
    return "@elite." + toString(binding);
}

@private func value(f: ScalarFlow, id: Int) -> String {
    let inst = f.code.getOr(id, intValue(-1, 0));
    if (inst.op == "int" || inst.op == "bool") { return toString(inst.left); }
    return "%v" + toString(id);
}

@private func typed(f: ScalarFlow, id: Int) -> String {
    let inst = f.code.getOr(id, intValue(-1, 0));
    return llvmType(inst.kind) + " " + value(f, id);
}

@private func opcode(op: String) -> String {
    if (op == "Add") { return "add"; }
    if (op == "Subtract") { return "sub"; }
    if (op == "Multiply") { return "mul"; }
    if (op == "Divide") { return "sdiv"; }
    if (op == "Remainder") { return "srem"; }
    if (op == "BitAnd") { return "and"; }
    if (op == "BitOr") { return "or"; }
    if (op == "BitXor") { return "xor"; }
    if (op == "ShiftLeft") { return "shl"; }
    if (op == "ShiftRight") { return "ashr"; }
    if (op == "Equal") { return "icmp eq"; }
    if (op == "NotEqual") { return "icmp ne"; }
    if (op == "Less") { return "icmp slt"; }
    if (op == "LessEqual") { return "icmp sle"; }
    if (op == "Greater") { return "icmp sgt"; }
    if (op == "GreaterEqual") { return "icmp sge"; }
    return "";
}

@private func instruction(out: StringBuilder, f: ScalarFlow, id: Int, entry: Int) -> Bool {
    let inst = f.code.getOr(id, intValue(-1, 0));
    if (inst.op == "parameter" || inst.op == "int" || inst.op == "bool") { return true; }
    let result = "%v" + toString(id);
    if (inst.op == "Alloca") { return true; }
    if (inst.op == "Store") {
        return out.append("  store " + typed(f, inst.right) + ", ptr " + value(f, inst.left) + "\n");
    }
    if (inst.op == "Load") {
        return out.append("  " + result + " = load " + llvmType(inst.kind) + ", ptr " + value(f, inst.left) + "\n");
    }
    if (inst.op == "FieldGEP") {
        return out.append("  " + result + " = getelementptr i32, ptr " + value(f, inst.left) +
            ", i64 " + toString(inst.right) + "\n");
    }
    if (inst.op == "GEP" || inst.op == "BackGEP") {
        let stride = len(inst.kind) - 1;
        if (inst.op == "BackGEP") { stride = 0 - stride; }
        return out.append("  " + result + ".index = sext i32 " + value(f, inst.right) + " to i64\n" +
            "  " + result + ".cells = mul i64 " + result + ".index, " + toString(stride) + "\n" +
            "  " + result + " = getelementptr i32, ptr " + value(f, inst.left) + ", i64 " + result + ".cells\n");
    }
    if (inst.op == "Distance") {
        let base = f.code.getOr(inst.left, intValue(-1, 0));
        return out.append("  " + result + ".lhs = ptrtoint ptr " + value(f, inst.left) + " to i64\n" +
            "  " + result + ".rhs = ptrtoint ptr " + value(f, inst.right) + " to i64\n" +
            "  " + result + ".bytes = sub i64 " + result + ".lhs, " + result + ".rhs\n" +
            "  " + result + ".count = sdiv i64 " + result + ".bytes, " + toString(4 * (len(base.kind) - 1)) + "\n" +
            "  " + result + " = trunc i64 " + result + ".count to i32\n");
    }
    if (inst.op == "Pack") {
        let ty = llvmType(inst.kind);
        let prior = "poison";
        for (let i = 0; i < inst.arguments.size(); i++) {
            let name = "%v" + toString(id);
            if (i + 1 < inst.arguments.size()) { name = name + "." + toString(i); }
            let field = typed(f, inst.arguments.getOr(i, -1));
            if (!out.append("  " + name + " = insertvalue " + ty + " " + prior + ", " +
                field + ", " + toString(i) + "\n")) { return false; }
            prior = name;
        }
        return true;
    }
    if (!out.append("  %v" + toString(id) + " = ")) { return false; }
    if (inst.op == "Extract") {
        return out.append("extractvalue " + typed(f, inst.left) + ", " + toString(inst.right) + "\n");
    }
    if (inst.op == "phi") {
        if (!out.append("phi " + llvmType(inst.kind) + " ")) { return false; }
        for (let i = 0; i < inst.inputs.size(); i++) {
            let edge = inst.inputs.getOr(i, PhiInput(-1, -1));
            if (i > 0 && !out.append(", ")) { return false; }
            if (!out.append("[ " + value(f, edge.value) + ", %b" + toString(edge.predecessor) + " ]")) { return false; }
        }
        return out.append("\n");
    }
    if (inst.op == "DirectCall") {
        if (!out.append("call " + llvmType(inst.kind) + " " + symbol(inst.left, entry) + "(")) { return false; }
        for (let i = 0; i < inst.arguments.size(); i++) {
            if (i > 0 && !out.append(", ")) { return false; }
            if (!out.append(typed(f, inst.arguments.getOr(i, -1)))) { return false; }
        }
        return out.append(")\n");
    }
    if (inst.op == "Negate") { return out.append("sub i32 0, " + value(f, inst.left) + "\n"); }
    if (inst.op == "Complement" || inst.op == "Not") {
        return out.append("xor " + typed(f, inst.left) + ", -1\n");
    }
    let op = opcode(inst.op);
    return op != "" && out.append(op + " " + typed(f, inst.left) + ", " + value(f, inst.right) + "\n");
}

@private func terminator(out: StringBuilder, f: ScalarFlow, block: Block) -> Bool {
    if (block.op == "return") { return out.append("  ret " + typed(f, block.operand) + "\n"); }
    if (block.op == "jump") { return out.append("  br label %b" + toString(block.first) + "\n"); }
    return block.op == "branch" && out.append("  br " + typed(f, block.operand) +
        ", label %b" + toString(block.first) + ", label %b" + toString(block.second) + "\n");
}

specialize BlockValues = std.Vector(FlowQueue);

@private func functionIR(out: StringBuilder, f: ScalarFlow, sig: ScalarSignature, entry: Int) -> Bool {
    if (sig.result != "Int" && sig.result != "Bool" && tupleWidth(sig.result) == 0) { return false; }
    let linkage = "internal ";
    if (sig.binding == entry) { linkage = ""; }
    if (!out.append("define " + linkage + llvmType(sig.result) + " " + symbol(sig.binding, entry) + "(")) { return false; }
    for (let i = 0; i < sig.parameters.size(); i++) {
        let kind = sig.parameters.getOr(i, "");
        if (startsWith(kind, "Fn(")) { return false; }
        if (i > 0 && !out.append(", ")) { return false; }
        if (!out.append(llvmType(kind) + " %v" + toString(i))) { return false; }
    }
    if (!out.append(") {\n")) { return false; }

    // Loop backedges may reference later values. Preserve the original IDs
    // while regrouping interleaved instructions into LLVM basic blocks.
    let groups = makeBlockValues();
    for (let i = 0; i < f.blocks.size(); i++) {
        if (!groups.push(makeFlowQueue())) { return false; }
    }
    for (let i = 0; i < f.code.size(); i++) {
        let inst = f.code.getOr(i, intValue(-1, 0));
        let group = groups.getOr(inst.block, makeFlowQueue());
        if (!group.push(i)) { return false; }
    }
    for (let i = 0; i < f.blocks.size(); i++) {
        if (!out.append("b" + toString(i) + ":\n")) { return false; }
        // One slot per address-taken local per invocation, including loops.
        if (i == 0) {
            for (let j = 0; j < f.code.size(); j++) {
                let local = f.code.getOr(j, intValue(-1, 0));
                if (local.op == "Alloca" && !out.append("  %v" + toString(j) +
                    " = alloca i32, i32 " + toString(len(local.kind) - 1) + "\n")) { return false; }
            }
        }
        let group = groups.getOr(i, makeFlowQueue());
        for (let j = 0; j < group.size(); j++) {
            if (!instruction(out, f, group.getOr(j, -1), entry)) { return false; }
        }
        if (!terminator(out, f, f.blocks.getOr(i, jump(noStore(), -1)))) { return false; }
    }
    return out.append("}\n");
}

// Call only after lowerSource succeeds. Publish the module as a single string.
func scalarLLVM(program: ScalarProgram, entry: Int) -> String {
    let out = stringBuilder();
    let empty = ScalarSignature(-1, "", makeSlotTypes());
    for (let i = 0; i < program.bodies.size(); i++) {
        let sig = program.signatures.getOr(i, empty);
        let f = program.bodies.getOr(i, scalarFlow());
        if (!functionIR(out, f, sig, entry)) { return ""; }
    }
    return toString(out);
}
