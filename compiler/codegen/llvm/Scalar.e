import compiler.codegen.llvm.ClosureLifetime;
import compiler.codegen.Arrays;
// Textual LLVM IR for verified B8 programs. Numeric binding IDs keep overloads and files distinct.
import compiler.analysis.dataflow;
import compiler.ir.flow;
import compiler.ir.ssa.Scalar;
import std.strings;

func scalarFunctionPointer(kind: String) -> Bool {
    return startsWith(kind, "CFn(") || startsWith(kind, "Fn(");
}

@private func llvmType(kind: String) -> String {
    if (kind == "Float") { return "double"; }
    if (startsWith(kind, "Fn(")) { return "{ ptr, ptr }"; }
    if (startsWith(kind, "CFn(")) { return "ptr"; }
    if (startsWith(kind, "*")) { return "ptr"; }
    if (kind == "Int64") { return "i64"; }
    let count = stringCount(kind);
    if (count > 0) { return "<" + toString(count) + " x ptr>"; }
    if (kind == "String" || kind == "Array") { return "ptr"; }
    if (kind == "Bool") { return "i1"; }
    if (kind == "Void") { return "void"; }
    let width = tupleWidth(kind);
    if (width == 0) { return "i32"; }
    let text = std.Vector(UInt8)();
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
    if (inst.op == "null") { return "null"; }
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

@private func cParameters(sig: ScalarSignature) -> String {
    let text = "(";
    for (let i = 0; i < sig.parameters.size(); i++) {
        if (i > 0) { text = text + ", "; }
        let kind = sig.parameters.getOr(i, "");
        if (kind == "...") { text = text + kind; }
        else { text = text + llvmType(kind); }
    }
    return text + ")";
}

// A Fn value pairs a thunk address with an immutable snapshot. Each thunk
// unpacks the leading capture parameters of one lifted function. The SSA
// verifier has already checked the remaining parameter and result types.
@private func closureName(owner: Int, id: Int) -> String {
    return "cl." + toString(owner) + "." + toString(id);
}

@private func closureThunk(out: std.Vector(UInt8), inst: Instruction, name: String, entry: Int, program: ScalarProgram) -> Bool {
    let index = signatureIndex(program.signatures, inst.left);
    let sig = program.signatures.getOr(index, ScalarSignature(-1, "", makeSlotTypes()));
    if (index < 0 || program.externals.getOr(index, "") != "") { return false; }
    let count = inst.arguments.size();
    let layout = "%" + name;
    if (count > 0) {
        if (!out.append(layout + " = type { %elite.env")) { return false; }
        for (let i = 0; i < count; i++) {
            let kind = sig.parameters.getOr(i, "");
            // String literals are module globals and computed strings are interned
            // by the runtime, so the immutable pointer outlives the snapshot.
            if (kind != "Int" && kind != "Bool" && kind != "Int64" && kind != "String" &&
                kind != "Array" && !addressType(kind) && !scalarFunctionPointer(kind)) { return false; }
            if (!out.append(", " + llvmType(kind))) { return false; }
        }
        if (!out.append(" }\n")) { return false; }
        // The runtime iterates a list of dead environments. Destructors add
        // newly dead children to that list without recursive calls.
        if (!out.append("define internal ptr @drop." + name + "(ptr %env, ptr %head) {\n")) { return false; }
        let head = "%head";
        for (let i = 0; i < count; i++) {
            let kind = sig.parameters.getOr(i, "");
            if (kind != "Array" && !startsWith(kind, "Fn(")) { continue; }
            let n = toString(i);
            if (!out.append("  %p" + n + " = getelementptr " + layout + ", ptr %env, i32 0, i32 " + toString(i + 1) + "\n" +
                "  %a" + n + " = load " + llvmType(kind) + ", ptr %p" + n + "\n")) { return false; }
            if (kind == "Array") {
                if (!out.append("  call i32 @elite.ArrayFree(ptr %a" + n + ")\n")) { return false; }
            } else {
                if (!out.append("  %h" + n + " = call ptr @elite.drop({ ptr, ptr } %a" + n + ", ptr " + head + ")\n")) { return false; }
                head = "%h" + n;
            }
        }
        if (!out.append("  ret ptr " + head + "\n}\n")) { return false; }
    }
    let result = llvmType(sig.result);
    if (!out.append("define internal " + result + " @" + name + "(ptr %env")) { return false; }
    for (let i = count; i < sig.parameters.size(); i++) {
        if (!out.append(", " + llvmType(sig.parameters.getOr(i, "")) + " %a" + toString(i))) { return false; }
    }
    if (!out.append(") {\n")) { return false; }
    for (let i = 0; i < count; i++) {
        let n = toString(i);
        if (!out.append("  %p" + n + " = getelementptr " + layout + ", ptr %env, i32 0, i32 " + toString(i + 1) + "\n" +
            "  %a" + n + " = load " + llvmType(sig.parameters.getOr(i, "")) + ", ptr %p" + n + "\n")) { return false; }
    }
    let assign = "  %r = ";
    if (sig.result == "Void") { assign = "  "; }
    if (!out.append(assign + "call " + result + " " + symbol(inst.left, entry) + "(")) { return false; }
    for (let i = 0; i < sig.parameters.size(); i++) {
        if (i > 0 && !out.append(", ")) { return false; }
        if (!out.append(llvmType(sig.parameters.getOr(i, "")) + " %a" + toString(i))) { return false; }
    }
    if (sig.result == "Void") { return out.append(")\n  ret void\n}\n"); }
    return out.append(")\n  ret " + result + " %r\n}\n");
}

@private func closureValue(out: std.Vector(UInt8), f: ScalarFlow, inst: Instruction, name: String, dest: String) -> Bool {
    let env = "null";
    if (inst.arguments.size() > 0) {
        env = dest + ".env";
        if (!out.append("  " + env + " = call ptr @elite.capture(ptr @drop." + name + ", i64 ptrtoint (ptr getelementptr (%" +
            name + ", ptr null, i32 1) to i64))\n")) { return false; }
        for (let i = 0; i < inst.arguments.size(); i++) {
            let field = env + "." + toString(i);
            let arg = inst.arguments.getOr(i, -1);
            let captured = f.code.getOr(arg, intValue(-1, 0));
            if (startsWith(captured.kind, "Fn(") && !out.append("  call void @elite.retain(" + typed(f, arg) + ", i1 true)\n")) { return false; }
            if (captured.kind == "Array" && !out.append("  call void @elite.ArrayRetain(" + typed(f, arg) + ")\n")) { return false; }
            if (!out.append("  " + field + " = getelementptr %" + name + ", ptr " + env + ", i32 0, i32 " + toString(i + 1) + "\n" +
                "  store " + typed(f, inst.arguments.getOr(i, -1)) + ", ptr " + field + "\n")) { return false; }
        }
    }
    return out.append("  " + dest + " = insertvalue { ptr, ptr } { ptr @" + name + ", ptr null }, ptr " + env + ", 1\n");
}

@private func instruction(out: std.Vector(UInt8), f: ScalarFlow, id: Int, entry: Int, program: ScalarProgram, owner: Int) -> Bool {
    let inst = f.code.getOr(id, intValue(-1, 0));
    if (inst.op == "parameter" || inst.op == "int" || inst.op == "bool" || inst.op == "string" || inst.op == "int64" || inst.op == "null") { return true; }
    let result = "%v" + toString(id);
    if (inst.op == "Alloca") { return true; }
    if (inst.op == "HeapAlloc") {
        return out.append("  " + result + " = call ptr @elite.HeapAlloc(i32 " + value(f, inst.left) + ")\n");
    }
    if (inst.op == "HeapFree") {
        return out.append("  call void @elite.HeapFree(ptr " + value(f, inst.left) + ")\n");
    }
    if (inst.op == "ArrayAddress") {
        return out.append("  " + result + " = getelementptr i32, " + typed(f, inst.left) + ", " + typed(f, inst.right) + "\n");
    }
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
        if (inst.kind == "*P") { stride = 2; }
        if (inst.op == "BackGEP") { stride = 0 - stride; }
        return out.append("  " + result + ".index = sext i32 " + value(f, inst.right) + " to i64\n" +
            "  " + result + ".cells = mul i64 " + result + ".index, " + toString(stride) + "\n" +
            "  " + result + " = getelementptr i32, ptr " + value(f, inst.left) + ", i64 " + result + ".cells\n");
    }
    if (inst.op == "Distance" || inst.op == "PointerDiff") {
        let base = f.code.getOr(inst.left, intValue(-1, 0));
        let stride = 4 * (len(base.kind) - 1);
        if (base.kind == "*P") { stride = 8; }
        let quotient = result;
        let tail = "";
        if (inst.op == "Distance") {
            quotient = result + ".count";
            tail = "  " + result + " = trunc i64 " + quotient + " to i32\n";
        }
        return out.append("  " + result + ".lhs = ptrtoint ptr " + value(f, inst.left) + " to i64\n" +
            "  " + result + ".rhs = ptrtoint ptr " + value(f, inst.right) + " to i64\n" +
            "  " + result + ".bytes = sub i64 " + result + ".lhs, " + result + ".rhs\n" +
            "  " + quotient + " = sdiv i64 " + result + ".bytes, " + toString(stride) + "\n" + tail);
    }
    let dest = "  %v" + toString(id) + " = ";
    let tmp = "%tmp" + toString(id);
    if (inst.op == "double") {
        let decimal = program.literals.getOr(inst.left, "");
        // Only the decimal token from a FloatLiteral may enter LLVM text.
        let point = false;
        for (let i = 0; i < len(decimal); i++) {
            let c = Int(decimal[i]);
            if (c == 46 && !point && i > 0 && i + 1 < len(decimal)) { point = true; }
            else if (c < 48 || c > 57) { return false; }
        }
        return point && out.append(dest + "fadd double -0.0, " + decimal + "\n");
    }
    if (inst.op == "FloatJoin") {
        return out.append("  " + tmp + ".lo = zext " + typed(f, inst.left) + " to i64\n" +
            "  " + tmp + ".hi = zext " + typed(f, inst.right) + " to i64\n" +
            "  " + tmp + ".shift = shl i64 " + tmp + ".hi, 32\n" +
            "  " + tmp + ".bits = or i64 " + tmp + ".lo, " + tmp + ".shift\n" +
            dest + "bitcast i64 " + tmp + ".bits to double\n");
    }
    if (inst.op == "FloatLow" || inst.op == "FloatHigh") {
        if (!out.append("  " + tmp + ".bits = bitcast " + typed(f, inst.left) + " to i64\n")) { return false; }
        if (inst.op == "FloatLow") { return out.append(dest + "trunc i64 " + tmp + ".bits to i32\n"); }
        return out.append("  " + tmp + ".hi = lshr i64 " + tmp + ".bits, 32\n" +
            dest + "trunc i64 " + tmp + ".hi to i32\n");
    }
    if (inst.op == "FloatToInt") { return out.append(dest + "fptosi " + typed(f, inst.left) + " to i32\n"); }
    if (startsWith(inst.op, "Float")) {
        let op = inst.op[5:];
        let code = "";
        if (op == "Add") { code = "fadd"; }
        if (op == "Subtract") { code = "fsub"; }
        if (op == "Multiply") { code = "fmul"; }
        if (op == "Divide") { code = "fdiv"; }
        if (op == "Equal") { code = "fcmp oeq"; }
        if (op == "NotEqual") { code = "fcmp une"; }
        if (op == "Less") { code = "fcmp olt"; }
        if (op == "LessEqual") { code = "fcmp ole"; }
        if (op == "Greater") { code = "fcmp ogt"; }
        if (op == "GreaterEqual") { code = "fcmp oge"; }
        return code != "" && out.append(dest + code + " " + typed(f, inst.left) + ", " + value(f, inst.right) + "\n");
    }
    if (inst.op == "ZeroExtend") { return out.append(dest + "zext " + typed(f, inst.left) + " to i64\n"); }
    if (inst.op == "SignedToReal" || inst.op == "UnsignedToReal") {
        let code = "sitofp ";
        if (inst.op == "UnsignedToReal") { code = "uitofp "; }
        return out.append(dest + code + typed(f, inst.left) + " to double\n");
    }
    if (inst.op == "RealToSigned" || inst.op == "RealToUnsigned") {
        let code = "fptosi ";
        let target = "i32";
        if (inst.op == "RealToUnsigned") { code = "fptoui "; }
        if (inst.kind == "Int64") { target = "i64"; }
        return out.append(dest + code + typed(f, inst.left) + " to " + target + "\n");
    }
    if (inst.op == "UnpackSingle") {
        return out.append("  " + tmp + " = bitcast " + typed(f, inst.left) + " to float\n" +
            dest + "fpext float " + tmp + " to double\n");
    }
    if (inst.op == "PackSingle") {
        return out.append("  " + tmp + " = fptrunc " + typed(f, inst.left) + " to float\n" +
            dest + "bitcast float " + tmp + " to i32\n");
    }
    if (inst.op == "Truncate") { return out.append(dest + "trunc " + typed(f, inst.left) + " to i32\n"); }
    if (inst.op == "Extend") { return out.append(dest + "sext " + typed(f, inst.left) + " to i64\n"); }
    if (inst.op == "Length") {
        return out.append("  " + tmp + " = call i64 @strlen(" + typed(f, inst.left) + ")\n") &&
            out.append(dest + "trunc i64 " + tmp + " to i32\n");
    }
    let lhs = f.code.getOr(inst.left, intValue(-1, 0));
    if (inst.op == "Count") { return out.append(dest + "add i32 0, " + toString(stringCount(lhs.kind)) + "\n"); }
    if (inst.op == "ByteAt") {
        let str = typed(f, inst.left);
        let pos = typed(f, inst.right);
        return out.append("  " + tmp + ".size = call i64 @strlen(" + str + ")\n" +
            "  " + tmp + ".len = trunc i64 " + tmp + ".size to i32\n" +
            "  call void @elite.bounds(" + pos + ", i32 " + tmp + ".len)\n" +
            "  " + tmp + ".ptr = getelementptr i8, " + str + ", " + pos + "\n" +
            "  " + tmp + " = load i8, ptr " + tmp + ".ptr\n" +
            dest + "zext i8 " + tmp + " to i32\n");
    }
    if (inst.op == "Index") {
        return out.append("  call void @elite.bounds(" + typed(f, inst.right) + ", i32 " + toString(stringCount(lhs.kind)) + ")\n") &&
            out.append(dest + "extractelement " + typed(f, inst.left) + ", " + typed(f, inst.right) + "\n");
    }
    if (lhs.kind == "String" && (inst.op == "Equal" || inst.op == "NotEqual" ||
        inst.op == "Less" || inst.op == "LessEqual" || inst.op == "Greater" || inst.op == "GreaterEqual")) {
        return out.append("  " + tmp + " = call i32 @strcmp(" + typed(f, inst.left) + ", " + typed(f, inst.right) + ")\n") &&
            out.append(dest + opcode(inst.op) + " i32 " + tmp + ", 0\n");
    }
    if (inst.op == "Concat") {
        return out.append(dest + "call ptr @elite_bootstrap_concat(" + typed(f, inst.left) + ", " + typed(f, inst.right) + ")\n");
    }
    if (inst.op == "Slice") {
        let args = inst.arguments;
        return out.append(dest + "call ptr @elite.slice(" + typed(f, args.getOr(0, -1)) + ", " +
            typed(f, args.getOr(1, -1)) + ", " + typed(f, args.getOr(2, -1)) + ")\n");
    }
    // Runtime helpers have no source declaration or function binding.
    if (arraySignature(inst.op) != "") {
        if (!out.append(dest + "call " + llvmType(inst.kind) + " @elite." + inst.op + "(")) { return false; }
        for (let i = 0; i < inst.arguments.size(); i++) {
            if (i > 0 && !out.append(", ")) { return false; }
            if (!out.append(typed(f, inst.arguments.getOr(i, -1)))) { return false; }
        }
        return out.append(")\n");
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
    if (inst.op == "Closure" && startsWith(inst.kind, "Fn(")) {
        return closureValue(out, f, inst, closureName(owner, id), result);
    }
    let indirectFn = inst.op == "IndirectCall" && startsWith(lhs.kind, "Fn(");
    if (indirectFn && !out.append("  " + tmp + ".code = extractvalue " + typed(f, inst.left) + ", 0\n" +
        "  " + tmp + ".env = extractvalue " + typed(f, inst.left) + ", 1\n")) { return false; }
    if (inst.kind != "Void" && !out.append(dest)) { return false; }
    if (inst.kind == "Void" && !out.append("  ")) { return false; }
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
    if (inst.op == "Closure" || inst.op == "DirectCall" || inst.op == "IndirectCall") {
        let target = "";
        let signature = "";
        if (inst.op == "IndirectCall") {
            let callee = f.code.getOr(inst.left, intValue(-1, 0));
            if (!scalarFunctionPointer(callee.kind)) { return false; }
            target = value(f, inst.left);
            if (indirectFn) { target = tmp + ".code"; }
        } else {
            let index = signatureIndex(program.signatures, inst.left);
            let external = program.externals.getOr(index, "");
            target = symbol(inst.left, entry);
            if (external != "") {
                target = "@" + external;
                let sig = program.signatures.getOr(index, ScalarSignature(-1, "", makeSlotTypes()));
                if (sig.parameters.getOr(sig.parameters.size() - 1, "") == "...") {
                    signature = cParameters(sig) + " ";
                }
            }
            if (inst.op == "Closure") {
                if (!scalarFunctionPointer(inst.kind) || inst.arguments.size() != 0) { return false; }
                return out.append("select i1 true, ptr " + target + ", ptr null\n");
            }
        }
        if (inst.kind == "Void" && !out.append("call void " + signature + target + "(")) { return false; }
        if (inst.kind != "Void" && !out.append("call " + llvmType(inst.kind) + " " + signature + target + "(")) { return false; }
        if (indirectFn && !out.append("ptr " + tmp + ".env")) { return false; }
        for (let i = 0; i < inst.arguments.size(); i++) {
            if ((i > 0 || indirectFn) && !out.append(", ")) { return false; }
            if (!out.append(typed(f, inst.arguments.getOr(i, -1)))) { return false; }
        }
        return out.append(")\n");
    }
    if (inst.op == "Negate") {
        if (inst.kind == "Float") { return out.append("fneg double " + value(f, inst.left) + "\n"); }
        return out.append("sub i32 0, " + value(f, inst.left) + "\n");
    }
    if (inst.op == "Complement" || inst.op == "Not") {
        return out.append("xor " + typed(f, inst.left) + ", -1\n");
    }
    if (lhs.kind == "Float") {
        let op = "";
        if (inst.op == "Add") { op = "fadd"; }
        if (inst.op == "Subtract") { op = "fsub"; }
        if (inst.op == "Multiply") { op = "fmul"; }
        if (inst.op == "Divide") { op = "fdiv"; }
        if (inst.op == "Equal") { op = "fcmp oeq"; }
        if (inst.op == "NotEqual") { op = "fcmp one"; }
        if (inst.op == "Greater") { op = "fcmp ogt"; }
        if (inst.op == "GreaterEqual") { op = "fcmp oge"; }
        if (inst.op == "Less") { op = "fcmp olt"; }
        if (inst.op == "LessEqual") { op = "fcmp ole"; }
        return op != "" && out.append(op + " " + typed(f, inst.left) + ", " + value(f, inst.right) + "\n");
    }
    let op = opcode(inst.op);
    if (addressType(lhs.kind) && startsWith(op, "icmp s")) { op = "icmp u" + op[6:]; }
    return op != "" && out.append(op + " " + typed(f, inst.left) + ", " + value(f, inst.right) + "\n");
}

@private func terminator(out: std.Vector(UInt8), f: ScalarFlow, block: Block) -> Bool {
    if (block.op == "trap") { return out.append("  call void @llvm.trap()\n  unreachable\n"); }
    if (block.op == "return") {
        if (block.operand < 0) { return out.append("  ret void\n"); }
        return out.append("  ret " + typed(f, block.operand) + "\n");
    }
    if (block.op == "jump") { return out.append("  br label %b" + toString(block.first) + "\n"); }
    return block.op == "branch" && out.append("  br " + typed(f, block.operand) +
        ", label %b" + toString(block.first) + ", label %b" + toString(block.second) + "\n");
}

specialize BlockValues = std.SharedVector(FlowQueue);

@private func functionIR(out: std.Vector(UInt8), f: ScalarFlow, sig: ScalarSignature, entry: Int, program: ScalarProgram) -> Bool {
    let live = closureLiveness(f);
    for (let i = 0; i < f.code.size(); i++) {
        let inst = f.code.getOr(i, intValue(-1, 0));
        if (!startsWith(inst.kind, "Fn(")) { continue; }
        if (inst.op == "Closure" && !closureThunk(out, inst, closureName(sig.binding, i), entry, program)) { return false; }
    }
    let linkage = "internal ";
    if (sig.binding == entry) { linkage = ""; }
    if (!out.append("define " + linkage + llvmType(sig.result) + " " + symbol(sig.binding, entry) + "(")) { return false; }
    for (let i = 0; i < sig.parameters.size(); i++) {
        let kind = sig.parameters.getOr(i, "");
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
                if (local.op == "Alloca" && local.kind == "*P" && !out.append("  %v" + toString(j) +
                    " = alloca ptr\n")) { return false; }
                if (local.op == "Alloca" && local.kind != "*P" && !out.append("  %v" + toString(j) +
                    " = alloca i32, i32 " + toString(len(local.kind) - 1) + "\n")) { return false; }
            }
        }
        let group = groups.getOr(i, makeFlowQueue());
        for (let j = 0; j < group.size(); j++) {
            if (!instruction(out, f, group.getOr(j, -1), entry, program, sig.binding)) { return false; }
        }
        let term = f.blocks.getOr(i, jump(noStore(), -1));
        if (!closeEdge(out, f, live, i, term, value(f, term.operand))) { return false; }
        if (!terminator(out, f, term)) { return false; }
    }
    return out.append("}\n");
}

@private func stringGlobals(out: std.Vector(UInt8), program: ScalarProgram) -> Bool {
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
        out.append("declare ptr @elite_bootstrap_concat(ptr, ptr)\n");
}

// Check both bounds before pointer arithmetic. Unsigned comparisons reject negative indices.
@private func sliceHelper(out: std.Vector(UInt8)) -> Bool {
    return out.append("declare ptr @elite_bootstrap_slice(ptr, i32)\n") &&
        out.append("define internal ptr @elite.slice(ptr %s, i32 %lo, i32 %hi) {\n") &&
        out.append("  %len = call i64 @strlen(ptr %s)\n  %end = zext i32 %hi to i64\n") &&
        out.append("  %ordered = icmp ule i32 %lo, %hi\n  %inside = icmp ule i64 %end, %len\n") &&
        out.append("  %ok = and i1 %ordered, %inside\n  br i1 %ok, label %copy, label %bad\n") &&
        out.append("bad:\n  call void @llvm.trap()\n  unreachable\ncopy:\n") &&
        out.append("  %start = getelementptr i8, ptr %s, i32 %lo\n  %count = sub i32 %hi, %lo\n") &&
        out.append("  %result = call ptr @elite_bootstrap_slice(ptr %start, i32 %count)\n  ret ptr %result\n}\n");
}

// Call only after lowerSource succeeds. Publish the module as a single string.
func scalarLLVM(program: ScalarProgram, entry: Int) -> String {
    let out = std.Vector(UInt8)();
    if (usesArrays(program)) { out.append(arrayRuntime()); }
    if (!stringGlobals(out, program)) { return ""; }
    let trapUsed = false;
    let environments = false;
    let sliceUsed = false;
    let indexUsed = false;
    let heapUsed = false;
    let empty = ScalarSignature(-1, "", makeSlotTypes());
    for (let i = 0; i < program.bodies.size(); i++) {
        let sig = program.signatures.getOr(i, empty);
        let f = program.bodies.getOr(i, scalarFlow());
        for (let j = 0; !trapUsed && j < f.blocks.size(); j++) {
            let term = f.blocks.getOr(j, jump(noStore(), -1));
            trapUsed = term.op == "trap";
        }
        for (let j = 0; j < f.code.size(); j++) {
            let item = f.code.getOr(j, intValue(-1, 0));
            if (!environments && startsWith(item.kind, "Fn(")) {
                if (!closureRuntime(out, usesArrays(program))) { return ""; }
                environments = true;
            }
            if (item.op == "Slice") { sliceUsed = true; }
            if (item.op == "Index" || item.op == "ByteAt") { indexUsed = true; }
            if (item.op == "HeapAlloc" || item.op == "HeapFree") { heapUsed = true; }
        }
        let external = program.externals.getOr(i, "");
        if (external != "") {
            if (startsWith(sig.result, "Fn(")) { return ""; }
            for (let j = 0; j < sig.parameters.size(); j++) {
                if (startsWith(sig.parameters.getOr(j, ""), "Fn(")) { return ""; }
            }
            if (!out.append("declare " + llvmType(sig.result) + " @" + external + cParameters(sig) + "\n")) { return ""; }
        } else if (!functionIR(out, f, sig, entry, program)) { return ""; }
    }
    if (heapUsed) {
        if (!usesArrays(program) && !out.append("declare ptr @calloc(i64, i64)\ndeclare void @free(ptr)\ndeclare void @llvm.trap()\n")) { return ""; }
        if (!out.append("define internal ptr @elite.HeapAlloc(i32 %n) {\n" +
            "  %bytes = zext i32 %n to i64\n  %p = call ptr @calloc(i64 1, i64 %bytes)\n" +
            "  %ok = icmp ne ptr %p, null\n  br i1 %ok, label %ready, label %bad\n" +
            "bad:\n  call void @llvm.trap()\n  unreachable\nready:\n  ret ptr %p\n}\n" +
            "define internal void @elite.HeapFree(ptr %p) {\n  call void @free(ptr %p)\n  ret void\n}\n")) { return ""; }
    }
    if ((environments || trapUsed || sliceUsed || indexUsed) && !usesArrays(program) && !heapUsed && !out.append("declare void @llvm.trap()\n")) { return ""; }
    if (indexUsed && !out.append("define internal void @elite.bounds(i32 %i, i32 %n) {\n" +
        "  %ok = icmp ult i32 %i, %n\n  br i1 %ok, label %valid, label %bad\n" +
        "bad:\n  call void @llvm.trap()\n  unreachable\nvalid:\n  ret void\n}\n")) { return ""; }
    if (sliceUsed && !sliceHelper(out)) { return ""; }
    return toString(out);
}
