// Textual LLVM IR for verified B8 programs. The standalone driver has no
// LLVM library dependency. Numeric binding IDs keep overloads and files distinct.
import compiler.analysis;
import compiler.ir.flow;
import compiler.ir.lowering;
import std.strings;

@private func llvmType(kind: String) -> String {
    if (kind == "Int64") { return "i64"; }
    let count = stringCount(kind);
    if (count > 0) { return "<" + toString(count) + " x ptr>"; }
    if (kind == "String") { return "ptr"; }
    if (kind == "Bool") { return "i1"; }
    let width = tupleWidth(kind);
    if (width == 0) { return "i32"; }
    let text = stringBuilder();
    text.append("{ ");
    for (let i = 0; i < width; i++) {
        if (i > 0) { text.append(", "); }
        text.append(llvmType(tupleElement(kind, i)));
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
    if (inst.op == "int64") { return wideText(UInt64(wideLiteral(inst))); }
    if (inst.op == "string") { return "@.str." + toString(inst.left); }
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
    if (inst.op == "parameter" || inst.op == "int" || inst.op == "bool" || inst.op == "string" || inst.op == "int64") { return true; }
    let dest = "  %v" + toString(id) + " = ";
    let tmp = "%tmp" + toString(id);
    if (inst.op == "Extend") { return out.append(dest + "sext " + typed(f, inst.left) + " to i64\n"); }
    if (inst.op == "Length") {
        return out.append("  " + tmp + " = call i64 @strlen(" + typed(f, inst.left) + ")\n") &&
            out.append(dest + "trunc i64 " + tmp + " to i32\n");
    }
    let lhs = f.code.getOr(inst.left, intValue(-1, 0));
    if (inst.op == "Count") { return out.append(dest + "add i32 0, " + toString(stringCount(lhs.kind)) + "\n"); }
    if (inst.op == "Index") {
        return out.append("  call void @elite.bounds(" + typed(f, inst.right) + ", i32 " + toString(stringCount(lhs.kind)) + ")\n") &&
            out.append(dest + "extractelement " + typed(f, inst.left) + ", " + typed(f, inst.right) + "\n");
    }
    if ((inst.op == "Equal" || inst.op == "NotEqual") && lhs.kind == "String") {
        return out.append("  " + tmp + " = call i32 @strcmp(" + typed(f, inst.left) + ", " + typed(f, inst.right) + ")\n") &&
            out.append(dest + opcode(inst.op) + " i32 " + tmp + ", 0\n");
    }
    if (inst.op == "Concat") {
        return out.append(dest + "call ptr @elite_string_concat(" + typed(f, inst.left) + ", " + typed(f, inst.right) + ")\n");
    }
    if (inst.op == "Slice") {
        let args = inst.arguments;
        return out.append(dest + "call ptr @elite.slice(" + typed(f, args.getOr(0, -1)) + ", " +
            typed(f, args.getOr(1, -1)) + ", " + typed(f, args.getOr(2, -1)) + ")\n");
    }
    if (inst.op == "Pack" || inst.op == "Strings") {
        let insert = "insertvalue ";
        let index = ", ";
        if (inst.op == "Strings") { insert = "insertelement "; index = ", i32 "; }
        let ty = llvmType(inst.kind);
        let prior = "poison";
        for (let i = 0; i < inst.arguments.size(); i++) {
            let name = "%v" + toString(id);
            if (i + 1 < inst.arguments.size()) { name = name + "." + toString(i); }
            let field = typed(f, inst.arguments.getOr(i, -1));
            if (!out.append("  " + name + " = " + insert + ty + " " + prior + ", " +
                field + index + toString(i) + "\n")) { return false; }
            prior = name;
        }
        return true;
    }
    if (!out.append(dest)) { return false; }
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
    let linkage = "internal ";
    if (sig.binding == entry) { linkage = ""; }
    if (!out.append("define " + linkage + llvmType(sig.result) + " " + symbol(sig.binding, entry) + "(")) { return false; }
    for (let i = 0; i < sig.parameters.size(); i++) {
        if (i > 0 && !out.append(", ")) { return false; }
        if (!out.append(llvmType(sig.parameters.getOr(i, "")) + " %v" + toString(i))) { return false; }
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
        let group = groups.getOr(i, makeFlowQueue());
        for (let j = 0; j < group.size(); j++) {
            if (!instruction(out, f, group.getOr(j, -1), entry)) { return false; }
        }
        if (!terminator(out, f, f.blocks.getOr(i, jump(noStore(), -1)))) { return false; }
    }
    return out.append("}\n");
}

@private func stringGlobals(out: StringBuilder, program: ScalarProgram) -> Bool {
    let hex = "0123456789ABCDEF";
    for (let i = 0; i < program.literals.size(); i++) {
        let text = program.literals.getOr(i, "");
        if (!out.append("@.str." + toString(i) + " = private unnamed_addr constant [" +
            toString(len(text) + 1) + " x i8] c\"")) { return false; }
        for (let j = 0; j < len(text); j++) {
            let c = Int(text[j]);
            if (!out.appendByte(92) || !out.appendByte(Int(hex[c / 16])) || !out.appendByte(Int(hex[c % 16]))) { return false; }
        }
        if (!out.append("\\00\"\n")) { return false; }
    }
    return out.append("declare i64 @strlen(ptr)\ndeclare i32 @strcmp(ptr, ptr)\n") &&
        out.append("declare ptr @elite_string_concat(ptr, ptr)\n");
}

// Check both bounds before pointer arithmetic. Unsigned comparisons reject negative indices.
@private func sliceHelper(out: StringBuilder) -> Bool {
    return out.append("declare ptr @elite_string_slice(ptr, i32)\n") &&
        out.append("define internal ptr @elite.slice(ptr %s, i32 %lo, i32 %hi) {\n") &&
        out.append("  %len = call i64 @strlen(ptr %s)\n  %end = zext i32 %hi to i64\n") &&
        out.append("  %ordered = icmp ule i32 %lo, %hi\n  %inside = icmp ule i64 %end, %len\n") &&
        out.append("  %ok = and i1 %ordered, %inside\n  br i1 %ok, label %copy, label %bad\n") &&
        out.append("bad:\n  call void @llvm.trap()\n  unreachable\ncopy:\n") &&
        out.append("  %start = getelementptr i8, ptr %s, i32 %lo\n  %count = sub i32 %hi, %lo\n") &&
        out.append("  %result = call ptr @elite_string_slice(ptr %start, i32 %count)\n  ret ptr %result\n}\n");
}

// Call only after lowerSource succeeds. Publish the module as a single string.
func scalarLLVM(program: ScalarProgram, entry: Int) -> String {
    let out = stringBuilder();
    if (!stringGlobals(out, program)) { return ""; }
    let sliceUsed = false;
    let indexUsed = false;
    let empty = ScalarSignature(-1, "", makeSlotTypes());
    for (let i = 0; i < program.bodies.size(); i++) {
        let sig = program.signatures.getOr(i, empty);
        let f = program.bodies.getOr(i, scalarFlow());
        for (let j = 0; j < f.code.size(); j++) {
            let item = f.code.getOr(j, intValue(-1, 0));
            if (item.op == "Slice") { sliceUsed = true; }
            if (item.op == "Index") { indexUsed = true; }
        }
        if (!functionIR(out, f, sig, entry)) { return ""; }
    }
    if ((sliceUsed || indexUsed) && !out.append("declare void @llvm.trap()\n")) { return ""; }
    if (indexUsed && !out.append("define internal void @elite.bounds(i32 %i, i32 %n) {\n" +
        "  %ok = icmp ult i32 %i, %n\n  br i1 %ok, label %valid, label %bad\n" +
        "bad:\n  call void @llvm.trap()\n  unreachable\nvalid:\n  ret void\n}\n")) { return ""; }
    if (sliceUsed && !sliceHelper(out)) { return ""; }
    return toString(out);
}
