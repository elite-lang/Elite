import compiler.codegen.Scalar;
import compiler.analysis;
import compiler.ir.flow;
import compiler.ir.lowering;
import compiler.llvm;
import std.strings;
import std.io;

func elite_build_executable(ir: *Int8, path: String) -> Int;

struct Ref { let value: *Void; }
struct Backend {
    let ctx: *Void;
    let builder: *Void;
    let functions: [Ref;];
    let signatures: Signatures;
}

@private func scalarType(ctx: *Void, kind: String) -> *Void {
    if (kind == "Bool") { return LLVMInt1TypeInContext(ctx); }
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

@private func emitScalar(e: Backend, fn: *Void, inst: Instruction, values: [Ref;]) -> *Void {
    let b = e.builder;
    let op = inst.op;
    if (op == "parameter") { return LLVMGetParam(fn, inst.left); }
    if (op == "int" || op == "bool") {
        return LLVMConstInt(scalarType(e.ctx, inst.kind), Int64(inst.left), 0);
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
    let x = values[inst.left].value;
    let y = values[inst.right].value;
    if (op == "Add") { return LLVMBuildAdd(b, x, y, ""); }
    if (op == "Subtract") { return LLVMBuildSub(b, x, y, ""); }
    if (op == "Multiply") { return LLVMBuildMul(b, x, y, ""); }
    // LLVMIntPredicate uses signed ordering for Int.
    if (op == "Equal") { return LLVMBuildICmp(b, 32, x, y, ""); }
    if (op == "NotEqual") { return LLVMBuildICmp(b, 33, x, y, ""); }
    if (op == "Greater") { return LLVMBuildICmp(b, 38, x, y, ""); }
    if (op == "GreaterEqual") { return LLVMBuildICmp(b, 39, x, y, ""); }
    if (op == "Less") { return LLVMBuildICmp(b, 40, x, y, ""); }
    if (op == "LessEqual") { return LLVMBuildICmp(b, 41, x, y, ""); }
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
    for (let i = 0; i < f.code.size(); i++) {
        let inst = f.code.getOr(i, intValue(-1, 0));
        LLVMPositionBuilderAtEnd(e.builder, blocks[inst.block].value);
        values[i].value = emitScalar(e, fn, inst, values);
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
        if (t.op == "return") { LLVMBuildRet(e.builder, values[t.operand].value); }
        else if (t.op == "jump") { LLVMBuildBr(e.builder, blocks[t.first].value); }
        else { LLVMBuildCondBr(e.builder, values[t.operand].value, blocks[t.first].value, blocks[t.second].value); }
    }
    return true;
}

// Keep the direct builder for scalar modules. Import the verified textual
// lowering when globals, runtime helpers or wide values are needed.
@private func needsText(program: ScalarProgram) -> Bool {
    for (let i = 0; i < program.bodies.size(); i++) {
        let f = program.bodies.getOr(i, scalarFlow());
        for (let j = 0; j < f.code.size(); j++) {
            let inst = f.code.getOr(j, intValue(-1, 0));
            if (inst.kind == "String" || inst.kind == "Int64" || inst.op == "Strings") { return true; }
        }
    }
    return false;
}

@private func importModule(ctx: *Void, ir: String, output: String) -> Int {
    if (ir == "") { eprintln("Cannot emit scalar IR"); return 1; }
    let buffer = LLVMCreateMemoryBufferWithMemoryRangeCopy(ir, Int64(len(ir)), "scalar");
    defer LLVMDisposeMemoryBuffer(buffer);
    let m: *Void = null;
    let message: *Int8 = null;
    let invalid = LLVMParseIRInContext2(ctx, buffer, &m, &message) != 0;
    if (message != null) { LLVMDisposeMessage(message); }
    if (invalid) { eprintln("Cannot parse scalar IR"); return 1; }
    defer LLVMDisposeModule(m);
    return finishModule(m, output);
}

func compileScalar(program: ScalarProgram, entry: Int, output: String) -> Int {
    let ctx = LLVMContextCreate();
    defer LLVMContextDispose(ctx);
    if (needsText(program)) { return importModule(ctx, scalarLLVM(program, entry), output); }
    let m = LLVMModuleCreateWithNameInContext("scalar", ctx);
    defer LLVMDisposeModule(m);
    let b = LLVMCreateBuilderInContext(ctx);
    defer LLVMDisposeBuilder(b);
    let functions = new Ref[program.signatures.size()];
    defer delete[] functions;
    let e = Backend(ctx, b, functions, program.signatures);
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
    return finishModule(m, output);
}

@private func finishModule(m: *Void, output: String) -> Int {
    let message: *Int8 = null;
    let invalid = LLVMVerifyModule(m, 2, &message) != 0;
    if (message != null) { LLVMDisposeMessage(message); }
    if (invalid) { eprintln("LLVM module verification failed"); return 1; }
    let text = LLVMPrintModuleToString(m);
    defer LLVMDisposeMessage(text);
    return elite_build_executable(text, output);
}
