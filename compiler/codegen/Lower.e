import compiler.llvm;

// Stage 0 owns these read-only handles for the duration of elite_lower_i32.
func elite_ir_function(module: *Void, index: Int) -> *Void;
func elite_ir_arity(fn: *Void) -> Int;
func elite_ir_name(node: *Void) -> String;
func elite_ir_body(fn: *Void) -> *Void;
func elite_ir_op(node: *Void) -> String;
func elite_ir_operand(node: *Void, index: Int) -> *Void;
func elite_ir_integer(node: *Void) -> Int64;

func elite_ir_binding(node: *Void) -> *Void;
func elite_ir_cleanup(node: *Void, index: Int) -> *Void;

struct Slot { let key: *Void; let address: *Void; let next: *Slot; }
struct LoopTarget { let key: *Void; let next: *Void; let exit: *Void; let outer: *LoopTarget; }

struct Emitter {
    let ctx: *Void;
    let module: *Void;
    let builder: *Void;
    let fn: *Void;
    let i32: *Void;
    let alloc: *Void;
    let slots: *Slot;
    let loop: *LoopTarget;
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
    if (op == "true") { return LLVMConstInt(LLVMInt1TypeInContext(e.ctx), Int64(1), 0); }
    if (op == "false") { return LLVMConstInt(LLVMInt1TypeInContext(e.ctx), Int64(0), 0); }
    if (op == "read" || op == "assign" || op == "increment" || op == "decrement") {
        let key = elite_ir_binding(node);
        let slot = e.slots;
        while (slot != null && slot.key != key) { slot = slot.next; }
        if (slot == null) { return null; }
        if (op == "assign") {
            let value = emitValue(e, elite_ir_operand(node, 0));
            if (value == null) { return null; }
            LLVMBuildStore(e.builder, value, slot.address);
            return value;
        }
        let old = LLVMBuildLoad2(e.builder, e.i32, slot.address, "value");
        if (op == "read") { return old; }
        let one = LLVMConstInt(e.i32, Int64(1), 0);
        let updated = old;
        if (op == "increment") { updated = LLVMBuildAdd(e.builder, old, one, "inc"); }
        else { updated = LLVMBuildSub(e.builder, old, one, "dec"); }
        LLVMBuildStore(e.builder, updated, slot.address);
        return old;
    }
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
    // LLVMIntPredicate values from llvm-c/Core.h.
    if (op == "ne") { return LLVMBuildICmp(e.builder, 33, a, b, "different"); }
    if (op == "gt") { return LLVMBuildICmp(e.builder, 38, a, b, "greater"); }
    if (op == "ge") { return LLVMBuildICmp(e.builder, 39, a, b, "atLeast"); }
    if (op == "le") { return LLVMBuildICmp(e.builder, 41, a, b, "atMost"); }
    if (op == "eq") { return LLVMBuildICmp(e.builder, 32, a, b, "equal"); }
    if (op == "lt") { return LLVMBuildICmp(e.builder, 40, a, b, "less"); }
    return null;
}

@private func done(e: *Emitter) -> Bool {
    return LLVMGetBasicBlockTerminator(LLVMGetInsertBlock(e.builder)) != null;
}

@private func clean(e: *Emitter, node: *Void) -> Bool {
    let i = 0;
    let action = elite_ir_cleanup(node, i);
    while (action != null) {
        if (!emitStmt(e, action) || done(e)) { return false; }
        i++;
        action = elite_ir_cleanup(node, i);
    }
    return true;
}

@private func emitBranch(e: *Emitter, node: *Void) -> Bool {
    let input = elite_ir_operand(node, 0);
    let op = elite_ir_op(input);
    if (op == "true") { return emitStmt(e, elite_ir_operand(node, 1)); }
    if (op == "false") {
        let alternate = elite_ir_operand(node, 2);
        return alternate == null || emitStmt(e, alternate);
    }
    let test = emitValue(e, input);
    if (test == null) { return false; }
    let yes = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "then");
    let no = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "else");
    let end = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "join");
    LLVMBuildCondBr(e.builder, test, yes, no);
    LLVMPositionBuilderAtEnd(e.builder, yes);
    if (!emitStmt(e, elite_ir_operand(node, 1))) { return false; }
    let closed = done(e);
    if (!closed) { LLVMBuildBr(e.builder, end); }
    LLVMPositionBuilderAtEnd(e.builder, no);
    let other = elite_ir_operand(node, 2);
    if (other != null && !emitStmt(e, other)) { return false; }
    let both = closed && done(e);
    if (!done(e)) { LLVMBuildBr(e.builder, end); }
    LLVMPositionBuilderAtEnd(e.builder, end);
    if (both) { LLVMBuildUnreachable(e.builder); }
    return true;
}

@private func emitLoop(e: *Emitter, node: *Void, kind: String) -> Bool {
    let counted = kind == "for";
    if (counted && !emitStmt(e, elite_ir_operand(node, 2))) { return false; }
    let test = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "test");
    let body = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "body");
    let exit = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "exit");
    let next = test;
    if (counted) { next = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "step"); }
    if (counted || kind == "while") { LLVMBuildBr(e.builder, test); }
    else { LLVMBuildBr(e.builder, body); }
    let loop = LoopTarget(elite_ir_binding(node), next, exit, e.loop);
    e.loop = &loop;
    LLVMPositionBuilderAtEnd(e.builder, body);
    let ok = emitStmt(e, elite_ir_operand(node, 1));
    e.loop = loop.outer;
    if (!ok) { return false; }
    if (!done(e)) { LLVMBuildBr(e.builder, next); }
    if (counted) {
        LLVMPositionBuilderAtEnd(e.builder, next);
        if (emitValue(e, elite_ir_operand(node, 3)) == null) { return false; }
        LLVMBuildBr(e.builder, test);
    }
    LLVMPositionBuilderAtEnd(e.builder, test);
    // A post-test body can return or break before the first condition.
    if (LLVMGetFirstUse(LLVMBasicBlockAsValue(test)) == null) {
        LLVMBuildUnreachable(e.builder);
    } else {
        let input = elite_ir_operand(node, 0);
        let op = elite_ir_op(input);
        if (op == "true" || op == "false") {
            if ((op == "true") != (kind == "doUntil")) { LLVMBuildBr(e.builder, body); }
            else { LLVMBuildBr(e.builder, exit); }
        } else {
            let condition = emitValue(e, input);
            if (condition == null) { return false; }
            if (kind == "doUntil") { LLVMBuildCondBr(e.builder, condition, exit, body); }
            else { LLVMBuildCondBr(e.builder, condition, body, exit); }
        }
    }
    LLVMPositionBuilderAtEnd(e.builder, exit);
    if (LLVMGetFirstUse(LLVMBasicBlockAsValue(exit)) == null) { LLVMBuildUnreachable(e.builder); }
    return true;
}

@private func emitStmt(e: *Emitter, node: *Void) -> Bool {
    if (node == null) { return false; }
    let kind = elite_ir_op(node);
    if (kind == "statements") {
        let i = 0;
        let stmt = elite_ir_operand(node, i);
        while (stmt != null) {
            if (!emitStmt(e, stmt)) { return false; }
            if (done(e)) { return true; }
            i++;
            stmt = elite_ir_operand(node, i);
        }
        return clean(e, node);
    }
    if (kind == "defer") { return true; }
    if (kind == "if") { return emitBranch(e, node); }
    if (kind == "while" || kind == "for" || kind == "doWhile" || kind == "doUntil") {
        return emitLoop(e, node, kind);
    }
    if (kind == "break" || kind == "continue") {
        let target = e.loop;
        while (target != null && target.key != elite_ir_binding(node)) { target = target.outer; }
        if (target == null || !clean(e, node)) { return false; }
        if (kind == "break") { LLVMBuildBr(e.builder, target.exit); }
        else { LLVMBuildBr(e.builder, target.next); }
        return true;
    }
    let input = elite_ir_operand(node, 0);
    if (kind == "local") {
        let address = LLVMBuildAlloca(e.alloc, e.i32, "local");
        e.slots = new Slot(elite_ir_binding(node), address, e.slots);
        if (input == null) { return true; }
        let init = emitValue(e, input);
        if (init == null) { return false; }
        LLVMBuildStore(e.builder, init, address);
        return true;
    }
    if (kind == "expression") { return emitValue(e, input) != null; }
    if (kind == "return") {
        let result = emitValue(e, input);
        if (result == null || !clean(e, node)) { return false; }
        LLVMBuildRet(e.builder, result);
        return true;
    }
    return false;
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
        // Emit all stack slots in a dedicated entry block, including loop locals.
        let alloc = LLVMCreateBuilderInContext(ctx);
        let e = Emitter(ctx, module, builder, fn, i32, alloc, null, null);
        LLVMPositionBuilderAtEnd(alloc, LLVMAppendBasicBlockInContext(ctx, fn, "entry"));
        let start = LLVMAppendBasicBlockInContext(ctx, fn, "start");
        LLVMPositionBuilderAtEnd(builder, start);
        let ok = emitStmt(&e, elite_ir_body(item)) && done(&e);
        LLVMBuildBr(alloc, start);
        LLVMDisposeBuilder(alloc);
        while (e.slots != null) {
            let slot = e.slots;
            e.slots = slot.next;
            delete slot;
        }
        if (!ok) { return 3; }
    }
    return 0;
}
