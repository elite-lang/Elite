import compiler.codegen.llvm.Run;
import compiler.codegen.Arrays;
import compiler.codegen.llvm.Scalar;
import compiler.analysis.dataflow;
import compiler.ir.flow;
import compiler.ir.ssa.Scalar;
import compiler.codegen.llvm.api;
import std.strings;
import std.io;

func elite_build_executable_opt(ir: *Int8, path: String, level: Int) -> Int;
@private func puts(text: *Int8) -> Int;
@private func elite_owned_text(text: *Int8) -> String;

struct Ref { let value: *Void; }
struct Backend {
    let ctx: *Void;
    let builder: *Void;
    let functions: [Ref;];
    let signatures: Signatures;
    let literals: SlotTypes;
}

@private func callPartCount(kind: String) -> Int {
    if (!startsWith(kind, "Fn(") && !startsWith(kind, "CFn(")) { return 0; }
    let family = 2;
    if (startsWith(kind, "CFn(")) { family = 3; }
    let depth = 0;
    let count = 1;
    for (let i = family + 1; i < len(kind); i++) {
        let ch = view(kind).byteAt(i);
        if (depth == 0 && ch == 44) { count++; }
        else if (ch == 40 || ch == 91) { depth++; }
        else if (ch == 41 || ch == 93) { depth--; }
    }
    return count;
}

@private func callPart(kind: String, index: Int) -> String {
    let family = 2;
    if (startsWith(kind, "CFn(")) { family = 3; }
    let depth = 0;
    let start = family + 1;
    let current = 0;
    for (let i = start; i < len(kind); i++) {
        let ch = view(kind).byteAt(i);
        if (depth == 0 && (ch == 44 || ch == 41)) {
            if (current == index) { return kind[start:i]; }
            current++;
            start = i + 1;
        } else if (ch == 40 || ch == 91) { depth++; }
        else if (ch == 41 || ch == 93) { depth--; }
    }
    return "Int";
}

@private func scalarType(ctx: *Void, kind: String) -> *Void {
    if (startsWith(kind, "*")) { return LLVMPointerTypeInContext(ctx, 0); }
    if (kind == "Void") { return LLVMVoidTypeInContext(ctx); }
    if (kind == "Bool") { return LLVMInt1TypeInContext(ctx); }
    if (kind == "Float") { return LLVMDoubleTypeInContext(ctx); }
    let width = tupleWidth(kind);
    if (width == 0) { return LLVMInt32TypeInContext(ctx); }
    let fields = new Ref[width];
    defer delete[] fields;
    for (let i = 0; i < width; i++) {
        fields[i].value = scalarType(ctx, tupleElement(kind, i));
    }
    return LLVMStructTypeInContext(ctx, &fields[0].value, width, 0);
}

@private func declareScalar(ctx: *Void, m: *Void, sig: ScalarSignature, name: String) -> *Void {
    let count = sig.parameters.size();
    let types = new Ref[count + 1];
    defer delete[] types;
    for (let i = 0; i < count; i++) {
        types[i].value = scalarType(ctx, sig.parameters.getOr(i, ""));
    }
    let ty = LLVMFunctionType(scalarType(ctx, sig.result), &types[0].value, count, 0);
    return LLVMAddFunction(m, name, ty);
}

// Each flattened addressable field occupies one i32 cell, including Bool.
@private func storage(ctx: *Void, kind: String) -> *Void {
    if (startsWith(kind, "Fn(") || startsWith(kind, "CFn(") || startsWith(kind, "*")) {
        return LLVMPointerTypeInContext(ctx, 0);
    }
    if (kind == "Float") { return LLVMDoubleTypeInContext(ctx); }
    return LLVMArrayType2(LLVMInt32TypeInContext(ctx), Int64(len(kind) - 1));
}

@private func emitScalar(e: Backend, fn: *Void, f: ScalarFlow, inst: Instruction, values: [Ref;]) -> *Void {
    let b = e.builder;
    let op = inst.op;
    if (op == "parameter") { return LLVMGetParam(fn, inst.left); }
    if (op == "int" || op == "bool") {
        return LLVMConstInt(scalarType(e.ctx, inst.kind), Int64(inst.left), 0);
    }
    if (op == "null") { return LLVMConstNull(LLVMPointerTypeInContext(e.ctx, 0)); }
    if (op == "double") {
        return LLVMConstRealOfString(LLVMDoubleTypeInContext(e.ctx), e.literals.getOr(inst.left, "0.0"));
    }
    if (op == "phi") { return LLVMBuildPhi(b, scalarType(e.ctx, inst.kind), ""); }
    if (op == "Pack") {
        let record = LLVMGetUndef(scalarType(e.ctx, inst.kind));
        for (let i = 0; i < inst.arguments.size(); i++) {
            let field = values[inst.arguments.getOr(i, -1)].value;
            record = LLVMBuildInsertValue(b, record, field, i, "");
        }
        return record;
    }
    if (op == "Extract") {
        return LLVMBuildExtractValue(b, values[inst.left].value, inst.right, "");
    }
    if (op == "DirectCall") {
        let index = signatureIndex(e.signatures, inst.left);
        if (index < 0) { return null; }
        let target = e.functions[index].value;
        let count = inst.arguments.size();
        let args = new Ref[count + 1];
        defer delete[] args;
        for (let i = 0; i < count; i++) {
            args[i].value = values[inst.arguments.getOr(i, -1)].value;
        }
        return LLVMBuildCall2(b, LLVMGlobalGetValueType(target), target, &args[0].value, count, "");
    }
    if (op == "Closure") {
        if (inst.arguments.size() != 0) { return null; }
        let index = signatureIndex(e.signatures, inst.left);
        if (index < 0) { return null; }
        return e.functions[index].value;
    }
    if (op == "IndirectCall") {
        let callee = values[inst.left].value;
        let calleeInst = f.code.getOr(inst.left, intValue(-1, 0));
        let parts = callPartCount(calleeInst.kind);
        if (parts == 0) { return null; }
        let count = inst.arguments.size();
        let types = new Ref[count + 1];
        defer delete[] types;
        for (let i = 0; i < count; i++) {
            types[i].value = scalarType(e.ctx, callPart(calleeInst.kind, i));
        }
        let args = new Ref[count + 1];
        defer delete[] args;
        for (let i = 0; i < count; i++) {
            args[i].value = values[inst.arguments.getOr(i, -1)].value;
        }
        let result = scalarType(e.ctx, callPart(calleeInst.kind, parts - 1));
        return LLVMBuildCall2(b, LLVMFunctionType(result, &types[0].value, count, 0), callee, &args[0].value, count, "");
    }
    let x = values[inst.left].value;
    if (op == "floatLo" || op == "floatHi") {
        let bits = LLVMBuildBitCast(b, x, LLVMIntTypeInContext(e.ctx, 64), "");
        if (op == "floatLo") { return LLVMBuildTrunc(b, bits, LLVMInt32TypeInContext(e.ctx), ""); }
        let high = LLVMBuildLShr(b, bits, LLVMConstInt(LLVMIntTypeInContext(e.ctx, 64), 32, 0), "");
        return LLVMBuildTrunc(b, high, LLVMInt32TypeInContext(e.ctx), "");
    }
    if (op == "joinFloat") {
        let wide = LLVMIntTypeInContext(e.ctx, 64);
        let lo = LLVMBuildZExt(b, x, wide, "");
        let hi = LLVMBuildZExt(b, values[inst.right].value, wide, "");
        let shifted = LLVMBuildShl(b, hi, LLVMConstInt(wide, 32, 0), "");
        let bits = LLVMBuildOr(b, lo, shifted, "");
        return LLVMBuildBitCast(b, bits, LLVMDoubleTypeInContext(e.ctx), "");
    }
    if (op == "Negate") {
        if (inst.kind == "Float") { return LLVMBuildFNeg(b, x, ""); }
        return LLVMBuildNeg(b, x, "");
    }
    if (op == "Not" || op == "Complement") { return LLVMBuildNot(b, x, ""); }
    if (op == "Load") { return LLVMBuildLoad2(b, scalarType(e.ctx, inst.kind), x, ""); }
    if (op == "Store") { return LLVMBuildStore(b, values[inst.right].value, x); }
    if (op == "FieldGEP") {
        let cell = LLVMInt32TypeInContext(e.ctx);
        let offset = LLVMConstInt(cell, Int64(inst.right), 0);
        return LLVMBuildGEP2(b, cell, x, &offset, 1, "");
    }
    if (op == "GEP" || op == "BackGEP") {
        let word = LLVMIntTypeInContext(e.ctx, 64);
        let offset = LLVMBuildIntCast2(b, values[inst.right].value, word, 1, "");
        if (op == "BackGEP") { offset = LLVMBuildSub(b, LLVMConstInt(word, 0, 0), offset, ""); }
        return LLVMBuildGEP2(b, storage(e.ctx, inst.kind), x, &offset, 1, "");
    }
    if (op == "Distance") {
        let source = f.code.getOr(inst.left, intValue(-1, 0));
        let diff = LLVMBuildPtrDiff2(b, storage(e.ctx, source.kind), x, values[inst.right].value, "");
        return LLVMBuildIntCast2(b, diff, LLVMInt32TypeInContext(e.ctx), 1, "");
    }
    let y = values[inst.right].value;
    let leftInst = f.code.getOr(inst.left, intValue(-1, 0));
    if (inst.kind == "Float" || leftInst.kind == "Float") {
        if (op == "Add") { return LLVMBuildFAdd(b, x, y, ""); }
        if (op == "Subtract") { return LLVMBuildFSub(b, x, y, ""); }
        if (op == "Multiply") { return LLVMBuildFMul(b, x, y, ""); }
        if (op == "Divide") { return LLVMBuildFDiv(b, x, y, ""); }
        if (op == "Equal") { return LLVMBuildFCmp(b, 1, x, y, ""); }
        if (op == "NotEqual") { return LLVMBuildFCmp(b, 6, x, y, ""); }
        if (op == "Greater") { return LLVMBuildFCmp(b, 2, x, y, ""); }
        if (op == "GreaterEqual") { return LLVMBuildFCmp(b, 3, x, y, ""); }
        if (op == "Less") { return LLVMBuildFCmp(b, 4, x, y, ""); }
        if (op == "LessEqual") { return LLVMBuildFCmp(b, 5, x, y, ""); }
        return null;
    }
    if (op == "Add") { return LLVMBuildAdd(b, x, y, ""); }
    if (op == "Subtract") { return LLVMBuildSub(b, x, y, ""); }
    if (op == "Multiply") { return LLVMBuildMul(b, x, y, ""); }
    if (op == "Divide") { return LLVMBuildSDiv(b, x, y, ""); }
    if (op == "Remainder") { return LLVMBuildSRem(b, x, y, ""); }
    if (op == "BitAnd") { return LLVMBuildAnd(b, x, y, ""); }
    if (op == "BitOr") { return LLVMBuildOr(b, x, y, ""); }
    if (op == "BitXor") { return LLVMBuildXor(b, x, y, ""); }
    if (op == "ShiftLeft") { return LLVMBuildShl(b, x, y, ""); }
    if (op == "ShiftRight") { return LLVMBuildAShr(b, x, y, ""); }
    // LLVMIntPredicate 34..37 compare addresses unsigned, 38..41 compare Int signed.
    let operand = f.code.getOr(inst.left, intValue(-1, 0));
    let order = 38;
    if (addressType(operand.kind)) { order = 34; }
    if (op == "Equal") { return LLVMBuildICmp(b, 32, x, y, ""); }
    if (op == "NotEqual") { return LLVMBuildICmp(b, 33, x, y, ""); }
    if (op == "Greater") { return LLVMBuildICmp(b, order, x, y, ""); }
    if (op == "GreaterEqual") { return LLVMBuildICmp(b, order + 1, x, y, ""); }
    if (op == "Less") { return LLVMBuildICmp(b, order + 2, x, y, ""); }
    if (op == "LessEqual") { return LLVMBuildICmp(b, order + 3, x, y, ""); }
    return null;
}

// lowerSource emits definitions before uses except for PHI inputs.
@private func emitBody(e: Backend, fn: *Void, f: ScalarFlow) -> Bool {
    let blocks = new Ref[f.blocks.size()];
    defer delete[] blocks;
    let values = new Ref[f.code.size() + 1];
    defer delete[] values;
    for (let i = 0; i < f.blocks.size(); i++) {
        blocks[i].value = LLVMAppendBasicBlockInContext(e.ctx, fn, "");
    }
    // Allocate once per invocation, even for declarations inside loops.
    LLVMPositionBuilderAtEnd(e.builder, blocks[0].value);
    for (let i = 0; i < f.code.size(); i++) {
        let local = f.code.getOr(i, intValue(-1, 0));
        if (local.op == "Alloca") {
            values[i].value = LLVMBuildAlloca(e.builder, storage(e.ctx, local.kind), "");
        }
    }
    for (let i = 0; i < f.code.size(); i++) {
        let inst = f.code.getOr(i, intValue(-1, 0));
        LLVMPositionBuilderAtEnd(e.builder, blocks[inst.block].value);
        if (inst.op != "Alloca") { values[i].value = emitScalar(e, fn, f, inst, values); }
        if (values[i].value == null) { return false; }
    }
    // Loop backedges may reference values emitted after the header.
    for (let i = 0; i < f.code.size(); i++) {
        let inst = f.code.getOr(i, intValue(-1, 0));
        if (inst.op != "phi") { continue; }
        for (let j = 0; j < inst.inputs.size(); j++) {
            let edge = inst.inputs.getOr(j, PhiInput(-1, -1));
            LLVMAddIncoming(values[i].value, &values[edge.value].value, &blocks[edge.predecessor].value, 1);
        }
    }
    for (let i = 0; i < f.blocks.size(); i++) {
        LLVMPositionBuilderAtEnd(e.builder, blocks[i].value);
        let t = f.blocks.getOr(i, jump(noStore(), -1));
        if (t.op == "return") {
            if (t.operand < 0) { LLVMBuildRetVoid(e.builder); }
            else { LLVMBuildRet(e.builder, values[t.operand].value); }
        }
        else if (t.op == "jump") { LLVMBuildBr(e.builder, blocks[t.first].value); }
        else { LLVMBuildCondBr(e.builder, values[t.operand].value, blocks[t.first].value, blocks[t.second].value); }
    }
    return true;
}

struct ScalarOptions {
    let command: String;
    let output: String;
    let library: String;
    let firstArg: Int;
    let level: Int;
}

// Keep the direct builder for scalar modules. Import the verified textual
// lowering when globals, runtime helpers or wide values are needed.
@private func needsText(program: ScalarProgram) -> Bool {
    if (usesArrays(program)) { return true; }
    for (let i = 0; i < program.bodies.size(); i++) {
        if (program.externals.getOr(i, "") != "") { return true; }
        let f = program.bodies.getOr(i, scalarFlow());
        for (let j = 0; j < f.blocks.size(); j++) {
            let term = f.blocks.getOr(j, jump(noStore(), -1));
            if (term.op == "trap") { return true; }
        }
        for (let j = 0; j < f.code.size(); j++) {
            let inst = f.code.getOr(j, intValue(-1, 0));
            if (scalarFunctionPointer(inst.kind) || inst.kind == "String" || inst.kind == "Int64" || inst.kind == "Float" || inst.kind == "Void" || inst.kind == "*P" || inst.op == "Strings" || inst.op == "null" || inst.op == "HeapAlloc" || inst.op == "HeapFree") { return true; }
        }
    }
    return false;
}

@private func importModule(ctx: *Void, shared: *Void, ir: String, options: ScalarOptions) -> Int {
    if (ir == "") { eprintln("Cannot emit scalar IR"); return 1; }
    let buffer = LLVMCreateMemoryBufferWithMemoryRangeCopy(ir, Int64(len(ir)), "scalar");
    defer LLVMDisposeMemoryBuffer(buffer);
    let m: *Void = null;
    let message: *Int8 = null;
    let invalid = LLVMParseIRInContext2(ctx, buffer, &m, &message) != 0;
    if (message != null) { LLVMDisposeMessage(message); }
    if (invalid) { eprintln("Cannot parse scalar IR"); return 1; }
    defer LLVMDisposeModule(m);
    return finishModule(m, shared, options);
}

func compileText(ir: String, options: ScalarOptions) -> Int {
    let ctx = LLVMContextCreate();
    let shared = LLVMOrcCreateNewThreadSafeContextFromLLVMContext(ctx);
    defer LLVMOrcDisposeThreadSafeContext(shared);
    return importModule(ctx, shared, ir, options);
}

func compileScalar(program: ScalarProgram, entry: Int, options: ScalarOptions) -> Int {
    let ctx = LLVMContextCreate();
    let shared = LLVMOrcCreateNewThreadSafeContextFromLLVMContext(ctx);
    defer LLVMOrcDisposeThreadSafeContext(shared);
    if (needsText(program)) { return importModule(ctx, shared, scalarLLVM(program, entry), options); }
    let m = LLVMModuleCreateWithNameInContext("scalar", ctx);
    defer LLVMDisposeModule(m);
    let b = LLVMCreateBuilderInContext(ctx);
    defer LLVMDisposeBuilder(b);
    let functions = new Ref[program.signatures.size()];
    defer delete[] functions;
    let e = Backend(ctx, b, functions, program.signatures, program.literals);
    for (let i = 0; i < program.signatures.size(); i++) {
        let sig = program.signatures.getOr(i, ScalarSignature(-1, "", makeSlotTypes()));
        let name = "elite.fn." + toString(sig.binding);
        if (sig.binding == entry) { name = "main"; }
        functions[i].value = declareScalar(ctx, m, sig, name);
    }
    for (let i = 0; i < program.bodies.size(); i++) {
        if (!emitBody(e, functions[i].value, program.bodies.getOr(i, scalarFlow()))) {
            eprintln("Cannot lower scalar SSA");
            return 1;
        }
    }
    return finishModule(m, shared, options);
}

@private func rebuildModule(m: *Void) -> *Void {
    let printed = LLVMPrintModuleToString(m);
    if (printed == null) { return null; }
    defer LLVMDisposeMessage(printed);
    let ir = elite_owned_text(printed);
    let buffer = LLVMCreateMemoryBufferWithMemoryRangeCopy(ir, Int64(len(ir)), "rebuild");
    defer LLVMDisposeMemoryBuffer(buffer);
    let parsed: *Void = null;
    let message: *Int8 = null;
    let invalid = LLVMParseIRInContext2(LLVMGetModuleContext(m), buffer, &parsed, &message) != 0;
    if (message != null) { LLVMDisposeMessage(message); }
    if (invalid) {
        if (parsed != null) { LLVMDisposeModule(parsed); }
        return null;
    }
    return parsed;
}

@private func emitReady(m: *Void, shared: *Void, options: ScalarOptions) -> Int {
    if (options.command == "--run") { return runScalar(m, shared, options.library, options.firstArg); }
    let text = LLVMPrintModuleToString(m);
    defer LLVMDisposeMessage(text);
    if (options.command == "--emit-llvm") {
        if (puts(text) < 0) { return 1; }
        return 0;
    }
    return elite_build_executable_opt(text, options.output, options.level);
}

@private func finishModule(m: *Void, shared: *Void, options: ScalarOptions) -> Int {
    let message: *Int8 = null;
    let invalid = LLVMVerifyModule(m, 2, &message) != 0;
    if (message != null) { LLVMDisposeMessage(message); }
    if (invalid) { eprintln("LLVM module verification failed"); return 1; }
    if (options.level <= 0) { return emitReady(m, shared, options); }
    let rebuilt = rebuildModule(m);
    if (rebuilt == null) { eprintln("Cannot rebuild LLVM module"); return 1; }
    let passOptions = LLVMCreatePassBuilderOptions();
    let error = LLVMRunPasses(rebuilt, "default<O" + toString(options.level) + ">", null, passOptions);
    LLVMDisposePassBuilderOptions(passOptions);
    if (error != null) {
        LLVMConsumeError(error);
        LLVMDisposeModule(rebuilt);
        eprintln("LLVM optimization failed");
        return 1;
    }
    let status = emitReady(rebuilt, shared, options);
    LLVMDisposeModule(rebuilt);
    return status;
}
