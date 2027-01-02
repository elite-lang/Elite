import compiler.analysis.dataflow;
import compiler.ir.typed.Objects;
import compiler.ir.flow;
import compiler.ir.ssa.Scalar;
import compiler.ir.typed.Model;
import std.strings;

@private func storage(out: StringBuilder) -> Void {
    out.append("; Views are word offsets. Reallocation never invalidates an existing view.\n");
    out.append("@oo.data = internal global ptr null\n");
    out.append("@oo.used = internal global i32 0\n");
    out.append("@oo.capacity = internal global i32 0\n");
    out.append("declare ptr @realloc(ptr, i64)\n");
    out.append("declare void @free(ptr)\n");
    out.append("declare void @llvm.trap()\n");
    out.append("\n");
    out.append("define internal i32 @oo.allocate(i32 %words) {\n");
    out.append("  %offset = load i32, ptr @oo.used\n");
    out.append("  %limit = add i32 %offset, %words\n");
    out.append("  %overflow = icmp slt i32 %limit, 0\n");
    out.append("  br i1 %overflow, label %fail, label %check\n");
    out.append("check:\n");
    out.append("  %capacity = load i32, ptr @oo.capacity\n");
    out.append("  %fits = icmp ule i32 %limit, %capacity\n");
    out.append("  br i1 %fits, label %done, label %grow\n");
    out.append("grow:\n");
    out.append("  %old = load ptr, ptr @oo.data\n");
    out.append("  %wide = zext i32 %limit to i64\n");
    out.append("  %bytes = mul i64 %wide, 8\n");
    out.append("  %new = call ptr @realloc(ptr %old, i64 %bytes)\n");
    out.append("  %failed = icmp eq ptr %new, null\n");
    out.append("  br i1 %failed, label %fail, label %save\n");
    out.append("save:\n");
    out.append("  %size = shl i32 %limit, 1\n");
    out.append("  store i32 %size, ptr @oo.capacity\n");
    out.append("  store ptr %new, ptr @oo.data\n");
    out.append("  br label %done\n");
    out.append("fail:\n");
    out.append("  call void @llvm.trap()\n");
    out.append("  unreachable\n");
    out.append("done:\n");
    out.append("  store i32 %limit, ptr @oo.used\n");
    out.append("  ret i32 %offset\n");
    out.append("}\n");
    out.append("define internal ptr @oo.slot(i32 %object, i32 %index) {\n");
    out.append("  %data = load ptr, ptr @oo.data\n");
    out.append("  %offset = add i32 %object, %index\n");
    out.append("  %ptr = getelementptr i32, ptr %data, i32 %offset\n");
    out.append("  ret ptr %ptr\n");
    out.append("}\n");
}

@private func word(kind: String) -> String {
    if (kind == "Bool") { return "i1"; }
    return "i32";
}

@private func arguments(sig: ScalarSignature) -> String {
    let out = stringBuilder();
    for (let i = 0; i < sig.parameters.size(); i++) {
        if (i > 0) { out.append(", "); }
        out.append(word(sig.parameters.getOr(i, "")) + " %a" + toString(i));
    }
    return out.toString();
}

@private func constructor(out: StringBuilder, sig: ScalarSignature) -> Void {
    let head = "@oo.free." + toString(sig.binding);
    out.append("  %first = load i32, ptr " + head + "\n  %empty = icmp eq i32 %first, -1\n");
    out.append("  br i1 %empty, label %fresh, label %reuse\nfresh:\n");
    out.append("  %new = call i32 @oo.allocate(i32 " + toString(sig.parameters.size() + 2) + ")\n  br label %init\n");
    out.append("reuse:\n  %link = call ptr @oo.slot(i32 %first, i32 0)\n  %next = load i32, ptr %link\n");
    out.append("  store i32 %next, ptr " + head + "\n  br label %init\ninit:\n");
    out.append("  %id = phi i32 [ %new, %fresh ], [ %first, %reuse ]\n");
    out.append("  %rc = call ptr @oo.slot(i32 %id, i32 1)\n  store i32 1, ptr %rc\n");
    out.append("  %tag = call ptr @oo.slot(i32 %id, i32 0)\n");
    out.append("  store i32 " + toString(sig.binding) + ", ptr %tag\n");
    for (let i = 0; i < sig.parameters.size(); i++) {
        let index = toString(i);
        let ty = word(sig.parameters.getOr(i, ""));
        out.append("  %p" + index + " = call ptr @oo.slot(i32 %id, i32 " + toString(i + 2) + ")\n");
        out.append("  store " + ty + " %a" + index + ", ptr %p" + index + "\n");
    }
    out.append("  ret i32 %id\n");
}

// The tag becomes a free-list link only after releasing all owned fields.
@private func lifetime(out: StringBuilder, ir: ObjectIR, release: Bool) -> Void {
    out.append("  %rc = call ptr @oo.slot(i32 %a0, i32 1)\n  %old = load i32, ptr %rc\n");
    if (!release) {
        out.append("  %more = add i32 %old, 1\n  store i32 %more, ptr %rc\n  ret i32 %a0\n");
        return;
    }
    out.append("  %less = sub i32 %old, 1\n  store i32 %less, ptr %rc\n  %last = icmp eq i32 %less, 0\n");
    out.append("  br i1 %last, label %destroy, label %done\ndestroy:\n");
    out.append("  %slot = call ptr @oo.slot(i32 %a0, i32 0)\n  %tag = load i32, ptr %slot\n");
    out.append("  switch i32 %tag, label %invalid [\n");
    let cases = stringBuilder();
    for (let i = 0; i < ir.fields.size(); i++) {
        let leaf = ir.fields.keyOr(i, 0);
        let tag = toString(leaf);
        out.append("    i32 " + tag + ", label %class" + tag + "\n");
        cases.append("class" + tag + ":\n");
        let fields = ir.fields.getOr(leaf, makeSymbols());
        for (let j = fields.size() - 1; j >= 0; j--) {
            if (!ir.managed.contains(fields.getOr(j, 0))) { continue; }
            let suffix = tag + "." + toString(j);
            cases.append("  %p" + suffix + " = call ptr @oo.slot(i32 %a0, i32 " + toString(j + 2) + ")\n");
            cases.append("  %v" + suffix + " = load i32, ptr %p" + suffix + "\n");
            cases.append("  call i32 @elite." + toString(ir.release) + "(i32 %v" + suffix + ")\n");
        }
        cases.append("  %head" + tag + " = load i32, ptr @oo.free." + tag + "\n");
        cases.append("  store i32 %head" + tag + ", ptr %slot\n  store i32 %a0, ptr @oo.free." + tag + "\n  br label %done\n");
    }
    out.append("  ]\ninvalid:\n  call void @llvm.trap()\n  unreachable\n" + cases.toString());
    out.append("done:\n  ret i32 0\n");
}

// The lexical owner's fields are a prefix of every subclass layout.
@private func accessor(out: StringBuilder, ir: ObjectIR, field: Int, ty: String, write: Bool) -> Void {
    out.append("  %slot = call ptr @oo.slot(i32 %a0, i32 " + toString(ir.getters.getOr(field, 0)) + ")\n");
    if (ir.managed.contains(field)) {
        let retain = ir.retain;
        out.append("  %old = load i32, ptr %slot\n");
        if (write) {
            out.append("  call i32 @elite." + toString(retain + 1) + "(i32 %old)\n  store i32 %a1, ptr %slot\n");
            out.append("  %v = call i32 @elite." + toString(retain) + "(i32 %a1)\n");
        } else { out.append("  %v = call i32 @elite." + toString(retain) + "(i32 %old)\n"); }
        out.append("  ret i32 %v\n");
    } else if (write) {
        out.append("  store " + ty + " %a1, ptr %slot\n  ret " + ty + " %a1\n");
    } else {
        out.append("  %v = load " + ty + ", ptr %slot\n  ret " + ty + " %v\n");
    }
}

@private func dispatch(out: StringBuilder, ir: ObjectIR, method: Int, ty: String, args: String) -> Void {
    let targets = ir.targets.getOr(method, makeNodeRefs());
    let cases = stringBuilder();
    out.append("  %slot = call ptr @oo.slot(i32 %a0, i32 0)\n  %tag = load i32, ptr %slot\n");
    out.append("  switch i32 %tag, label %invalid [\n");
    for (let i = 0; i < targets.size(); i++) {
        let leaf = targets.keyOr(i, 0);
        let impl = targets.getOr(leaf, 0);
        let tag = toString(leaf);
        out.append("    i32 " + tag + ", label %class" + tag + "\n");
        cases.append("class" + tag + ":\n  %v" + tag + " = call " + ty + " @elite." + toString(impl) + "(" + args + ")\n");
        cases.append("  ret " + ty + " %v" + tag + "\n");
    }
    out.append("  ]\ninvalid:\n  call void @llvm.trap()\n  unreachable\n" + cases.toString());
}

func objectLLVM(ir: ObjectIR, program: ScalarProgram, entry: Int) -> String {
    let out = stringBuilder();
    storage(out);
    for (let i = 0; i < ir.fields.size(); i++) {
        let id = ir.fields.keyOr(i, 0);
        out.append("@oo.free." + toString(id) + " = internal global i32 -1\n");
    }
    for (let i = program.bodies.size(); i < program.signatures.size(); i++) {
        let sig = program.signatures.getOr(i, ScalarSignature(-1, "", makeSlotTypes()));
        let id = sig.binding;
        let ty = word(sig.result);
        let args = arguments(sig);
        out.append("define internal " + ty + " @elite." + toString(id) + "(" + args + ") {\n");
        if (id == ir.retain || id == ir.release) { lifetime(out, ir, id == ir.release); }
        else if (ir.fields.contains(id)) { constructor(out, sig); }
        else if (ir.getters.contains(id)) { accessor(out, ir, id, ty, false); }
        else if (ir.setters.contains(id)) { accessor(out, ir, ir.setters.getOr(id, 0), ty, true); }
        else { dispatch(out, ir, id, ty, args); }
        out.append("}\n");
    }
    out.append("define i32 @main() {\n  %result = call i32 @elite." + toString(entry) + "()\n");
    out.append("  %data = load ptr, ptr @oo.data\n  call void @free(ptr %data)\n  ret i32 %result\n}\n");
    return out.toString();
}
