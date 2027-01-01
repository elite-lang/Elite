import compiler.llvm;

// Stage 0 owns these read-only handles for the duration of elite_lower_i32.
func elite_ir_function(module: *Void, index: Int) -> *Void;
func elite_ir_arity(fn: *Void) -> Int;
func elite_ir_name(node: *Void) -> String;
func elite_ir_body(fn: *Void) -> *Void;
func elite_ir_op(node: *Void) -> String;
func elite_ir_operand(node: *Void, index: Int) -> *Void;
func elite_ir_integer(node: *Void) -> Int64;

struct Emitter {
    let ctx: *Void;
    let module: *Void;
    let builder: *Void;
    let fn: *Void;
    let i32: *Void;
}

@private func emitChoice(e: *Emitter, node: *Void) -> *Void {
    let test = emitValue(e, elite_ir_operand(node, 0));
    if (test == null) { return null; }
    let yes = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "yes");
    let no = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "no");
    let join = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "join");
    LLVMBuildCondBr(e.builder, test, yes, no);
    LLVMPositionBuilderAtEnd(e.builder, yes);
    let first = emitValue(e, elite_ir_operand(node, 1));
    if (first == null) { return null; }
    // A nested conditional changes the predecessor of the outer PHI.
    let left = LLVMGetInsertBlock(e.builder);
    LLVMBuildBr(e.builder, join);
    LLVMPositionBuilderAtEnd(e.builder, no);
    let second = emitValue(e, elite_ir_operand(node, 2));
    if (second == null) { return null; }
    let right = LLVMGetInsertBlock(e.builder);
    LLVMBuildBr(e.builder, join);
    LLVMPositionBuilderAtEnd(e.builder, join);
    let result = LLVMBuildPhi(e.builder, e.i32, "choice");
    LLVMAddIncoming(result, &first, &left, 1);
    LLVMAddIncoming(result, &second, &right, 1);
    return result;
}

@private func emitValue(e: *Emitter, node: *Void) -> *Void {
    if (node == null) { return null; }
    let op = elite_ir_op(node);
    if (op == "integer") { return LLVMConstInt(e.i32, elite_ir_integer(node), 0); }
    if (op == "parameter") { return LLVMGetParam(e.fn, 0); }
    if (op == "conditional") { return emitChoice(e, node); }
    if (op == "block") { return emitValue(e, elite_ir_operand(node, 0)); }
    if (op == "call") {
        let target = LLVMGetNamedFunction(e.module, elite_ir_name(node));
        if (target == null) { return null; }
        let signature = LLVMGlobalGetValueType(target);
        let input = elite_ir_operand(node, 0);
        if (input == null) { return LLVMBuildCall2(e.builder, signature, target, null, 0, "call"); }
        let arg = emitValue(e, input);
        if (arg == null) { return null; }
        return LLVMBuildCall2(e.builder, signature, target, &arg, 1, "call");
    }
    if (op == "unsupported") { return null; }
    let a = emitValue(e, elite_ir_operand(node, 0));
    if (a == null) { return null; }
    let b = emitValue(e, elite_ir_operand(node, 1));
    if (b == null) { return null; }
    if (op == "add") { return LLVMBuildAdd(e.builder, a, b, "sum"); }
    if (op == "sub") { return LLVMBuildSub(e.builder, a, b, "difference"); }
    if (op == "mul") { return LLVMBuildMul(e.builder, a, b, "product"); }
    if (op == "eq") { return LLVMBuildICmp(e.builder, 32, a, b, "equal"); }
    if (op == "lt") { return LLVMBuildICmp(e.builder, 40, a, b, "less"); }
    return null;
}

// The caller discards the entire output module on failure.
func elite_lower_i32(source: *Void, ctx: *Void, module: *Void, builder: *Void) -> Int {
    let i32 = LLVMInt32TypeInContext(ctx);
    let count = 0;
    let decl = elite_ir_function(source, count);
    while (decl != null) {
        let arity = elite_ir_arity(decl);
        if (arity < 0) { return 1; }
        let name = elite_ir_name(decl);
        if (LLVMGetNamedFunction(module, name) != null) { return 2; }
        let signature = LLVMFunctionType(i32, &i32, arity, 0);
        LLVMAddFunction(module, name, signature);
        count++;
        decl = elite_ir_function(source, count);
    }
    for (let i = 0; i < count; i++) {
        let item = elite_ir_function(source, i);
        let fn = LLVMGetNamedFunction(module, elite_ir_name(item));
        let e = Emitter(ctx, module, builder, fn, i32);
        LLVMPositionBuilderAtEnd(builder, LLVMAppendBasicBlockInContext(ctx, fn, "entry"));
        let result = emitValue(&e, elite_ir_body(item));
        if (result == null) { return 3; }
        LLVMBuildRet(builder, result);
    }
    return 0;
}
