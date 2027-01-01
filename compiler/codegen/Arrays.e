import compiler.ir.flow;
import compiler.ir.ssa.Scalar;
import std.strings;

func usesArrays(program: ScalarProgram) -> Bool {
    for (let i = 0; i < program.bodies.size(); i++) {
        let body = program.bodies.getOr(i, scalarFlow());
        for (let j = 0; j < body.code.size(); j++) {
            let inst = body.code.getOr(j, intValue(-1, 0));
            if (inst.kind == "Array" || arraySignature(inst.op) != "" || inst.op == "HeapAlloc" ||
                inst.op == "HeapGEP" || inst.op == "RecordFree" || inst.op == "ArrayLoadPtr" ||
                inst.op == "ArrayStorePtr") { return true; }
        }
    }
    return false;
}

// Shared helper definitions for both LLVM emitters. Each allocation holds
// total length, one extent per axis, then zeroed Int or row-pointer cells.
// One private word before the public header counts the owner and the
// closures sharing its cells. Indexing and shape offsets remain unchanged.
func arrayRuntime() -> String {
    let ir = stringBuilder();
    ir.append("declare ptr @calloc(i64, i64)\n");
    ir.append("declare void @free(ptr)\n");
    ir.append("declare void @llvm.trap()\n");
    ir.append("\n");
    ir.append("define internal i32 @elite.ArrayCheck(i32 %i, i32 %limit) {\n");
    ir.append("  %ok = icmp ult i32 %i, %limit\n");
    ir.append("  br i1 %ok, label %valid, label %bad\n");
    ir.append("bad:\n");
    ir.append("  call void @llvm.trap()\n");
    ir.append("  unreachable\n");
    ir.append("valid:\n");
    ir.append("  ret i32 %i\n");
    ir.append("}\n");
    ir.append("\n");
    ir.append("define internal i32 @elite.ArrayProduct(i32 %a, i32 %b) {\n");
    ir.append("  %x = zext i32 %a to i64\n");
    ir.append("  %y = zext i32 %b to i64\n");
    ir.append("  %n = mul i64 %x, %y\n");
    ir.append("  %fits = icmp ule i64 %n, 2147483647\n");
    ir.append("  %positive = icmp sge i32 %b, 0\n");
    ir.append("  %ok = and i1 %fits, %positive\n");
    ir.append("  br i1 %ok, label %valid, label %bad\n");
    ir.append("bad:\n");
    ir.append("  call void @llvm.trap()\n");
    ir.append("  unreachable\n");
    ir.append("valid:\n");
    ir.append("  %size = trunc i64 %n to i32\n");
    ir.append("  ret i32 %size\n");
    ir.append("}\n");
    ir.append("\n");
    ir.append("define internal ptr @elite.ArrayAlloc(i32 %n, i32 %rank) {\n");
    ir.append("  %x = zext i32 %n to i64\n");
    ir.append("  %r = zext i32 %rank to i64\n");
    ir.append("  %header = add i64 %r, 1\n");
    ir.append("  %count = add i64 %x, %header\n");
    ir.append("  %fits = icmp ule i64 %count, 2147483647\n");
    ir.append("  br i1 %fits, label %allocate, label %bad\n");
    ir.append("allocate:\n");
    ir.append("  %slots = add i64 %count, 1\n  %base = call ptr @calloc(i64 %slots, i64 8)\n");
    ir.append("  %ok = icmp ne ptr %base, null\n");
    ir.append("  br i1 %ok, label %valid, label %bad\n");
    ir.append("bad:\n");
    ir.append("  call void @llvm.trap()\n");
    ir.append("  unreachable\n");
    ir.append("valid:\n");
    ir.append("  store i64 1, ptr %base\n");
    ir.append("  %a = getelementptr i64, ptr %base, i64 1\n");
    ir.append("  store i32 %n, ptr %a\n");
    ir.append("  ret ptr %a\n");
    ir.append("}\n");
    ir.append("\n");
    ir.append("define internal void @elite.ArrayRetain(ptr %a) {\n");
    ir.append("  %base = getelementptr i64, ptr %a, i64 -1\n");
    ir.append("  %count = load i64, ptr %base\n");
    ir.append("  %next = add i64 %count, 1\n");
    ir.append("  store i64 %next, ptr %base\n");
    ir.append("  ret void\n");
    ir.append("}\n");
    ir.append("\n");
    ir.append("define internal i32 @elite.ArrayFree(ptr %a) {\n");
    ir.append("  %null = icmp eq ptr %a, null\n");
    ir.append("  br i1 %null, label %done, label %release\n");
    ir.append("release:\n");
    ir.append("  %base = getelementptr i64, ptr %a, i64 -1\n");
    ir.append("  %count = load i64, ptr %base\n");
    ir.append("  %next = sub i64 %count, 1\n");
    ir.append("  store i64 %next, ptr %base\n");
    ir.append("  %last = icmp eq i64 %next, 0\n");
    ir.append("  br i1 %last, label %drop, label %done\n");
    ir.append("drop:\n");
    ir.append("  call void @free(ptr %base)\n");
    ir.append("  br label %done\n");
    ir.append("done:\n");
    ir.append("  ret i32 0\n");
    ir.append("}\n");
    ir.append("\n");
    // Scalar cells and dimension headers are contiguous i32 words. Row
    // references retain their separate pointer-width indexing below.
    ir.append("define internal ptr @elite.RecordAlloc(i32 %n) {\n");
    ir.append("  %w = zext i32 %n to i64\n");
    ir.append("  %p = call ptr @calloc(i64 %w, i64 8)\n");
    ir.append("  %ok = icmp ne ptr %p, null\n");
    ir.append("  br i1 %ok, label %valid, label %bad\n");
    ir.append("bad:\n");
    ir.append("  call void @llvm.trap()\n");
    ir.append("  unreachable\n");
    ir.append("valid:\n");
    ir.append("  ret ptr %p\n");
    ir.append("}\n");
    ir.append("\n");
    ir.append("define internal i32 @elite.RecordFree(ptr %p) {\n");
    ir.append("  call void @free(ptr %p)\n");
    ir.append("  ret i32 0\n");
    ir.append("}\n");
    ir.append("\n");
    ir.append("define internal ptr @elite.ArrayLoadPtr(ptr %a, i32 %i) {\n");
    ir.append("  %p = getelementptr i64, ptr %a, i32 %i\n");
    ir.append("  %v = load ptr, ptr %p\n");
    ir.append("  ret ptr %v\n");
    ir.append("}\n");
    ir.append("\n");
    ir.append("define internal ptr @elite.ArrayStorePtr(ptr %a, i32 %i, ptr %v) {\n");
    ir.append("  %p = getelementptr i64, ptr %a, i32 %i\n");
    ir.append("  store ptr %v, ptr %p\n");
    ir.append("  ret ptr %v\n");
    ir.append("}\n");
    ir.append("\n");
    ir.append("define internal i32 @elite.ArrayLoad(ptr %a, i32 %i) {\n");
    ir.append("  %p = getelementptr i32, ptr %a, i32 %i\n");
    ir.append("  %v = load i32, ptr %p\n");
    ir.append("  ret i32 %v\n");
    ir.append("}\n");
    ir.append("\n");
    ir.append("define internal i32 @elite.ArrayStore(ptr %a, i32 %i, i32 %v) {\n");
    ir.append("  %p = getelementptr i32, ptr %a, i32 %i\n");
    ir.append("  store i32 %v, ptr %p\n");
    ir.append("  ret i32 %v\n");
    ir.append("}\n");
    ir.append("\n");
    ir.append("define internal ptr @elite.ArrayRow(ptr %a, i32 %i) {\n");
    ir.append("  %p = getelementptr i64, ptr %a, i32 %i\n");
    ir.append("  %v = load ptr, ptr %p\n");
    ir.append("  ret ptr %v\n");
    ir.append("}\n");
    ir.append("\n");
    ir.append("define internal ptr @elite.ArrayReplace(ptr %a, i32 %i, ptr %v) {\n");
    ir.append("  %p = getelementptr i64, ptr %a, i32 %i\n");
    ir.append("  store ptr %v, ptr %p\n");
    ir.append("  ret ptr %v\n");
    ir.append("}\n");
    ir.append("\n");
    ir.append("define internal ptr @elite.ArrayRows(i32 %rows, i32 %cols) {\n");
    ir.append("  %n = call i32 @elite.ArrayProduct(i32 1, i32 %rows)\n");
    ir.append("  %m = call i32 @elite.ArrayProduct(i32 1, i32 %cols)\n");
    ir.append("  %a = call ptr @elite.ArrayAlloc(i32 %n, i32 1)\n");
    ir.append("  call i32 @elite.ArrayStore(ptr %a, i32 1, i32 %n)\n");
    ir.append("  br label %loop\n");
    ir.append("loop:\n");
    ir.append("  %i = phi i32 [0, %0], [%next, %body]\n");
    ir.append("  %done = icmp eq i32 %i, %n\n");
    ir.append("  br i1 %done, label %exit, label %body\n");
    ir.append("body:\n");
    ir.append("  %row = call ptr @elite.ArrayAlloc(i32 %m, i32 1)\n");
    ir.append("  call i32 @elite.ArrayStore(ptr %row, i32 1, i32 %m)\n");
    ir.append("  %slot = add i32 %i, 2\n");
    ir.append("  call ptr @elite.ArrayReplace(ptr %a, i32 %slot, ptr %row)\n");
    ir.append("  %next = add i32 %i, 1\n");
    ir.append("  br label %loop\n");
    ir.append("exit:\n");
    ir.append("  ret ptr %a\n");
    ir.append("}\n");
    return ir.toString();
}
