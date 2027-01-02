import compiler.codegen.llvm.api;

// Stage 0 owns these read-only handles for the duration of elite_lower_module.
func elite_ir_member(module: *Void, index: Int) -> *Void;
func elite_ir_arity(fn: *Void) -> Int;
func elite_ir_type(node: *Void, index: Int) -> *Void;
func elite_ir_allocated_type(node: *Void) -> *Void;
func elite_ir_allocation_rank(node: *Void) -> Int;
func elite_ir_array_element(node: *Void) -> *Void;
func elite_ir_pointee(node: *Void) -> *Void;
func elite_ir_c_abi(node: *Void) -> Int;
func elite_ir_field_count(node: *Void) -> Int;
func elite_ir_field_index(node: *Void) -> Int;
func elite_ir_parameter(decl: *Void, index: Int) -> *Void;
func elite_ir_place(node: *Void) -> *Void;
func elite_ir_name(node: *Void) -> String;
func elite_ir_body(fn: *Void) -> *Void;
func elite_ir_op(node: *Void) -> String;
func elite_ir_callee(node: *Void) -> *Void;
func elite_ir_operand(node: *Void, index: Int) -> *Void;
func elite_ir_integer(node: *Void) -> Int64;

func elite_ir_binding(node: *Void) -> *Void;
func elite_ir_cleanup(node: *Void, index: Int) -> *Void;

struct Slot { let key: *Void; let address: *Void; let next: *Slot; }
struct LoopTarget { let key: *Void; let next: *Void; let exit: *Void; let outer: *LoopTarget; }

// Index 0 describes the result. Each remaining entry describes one source
// argument and records its zero-based position in the lowered parameter list.
struct ABIArg {
    let storage: *Void;
    let first: *Void;
    let second: *Void;
    let indirect: Bool;
    let offset: Int;
    let zeroExtend: Bool;
}

struct Emitter {
    let ctx: *Void;
    let module: *Void;
    let builder: *Void;
    let fn: *Void;
    let decl: *Void;
    let result: ABIArg;
    let i32: *Void;
    let alloc: *Void;
    let slots: *Slot;
    let loop: *LoopTarget;
}

// A single pointer per element gives LLVM a contiguous handle array.
struct Handle { let value: *Void; }

// Named records are shared by parameters, local slots and constructor results.
// An opaque record reached again by value would require infinite storage.
@private func storageType(ctx: *Void, typeNode: *Void) -> *Void {
    if (typeNode == null) { return null; }
    let kind = elite_ir_op(typeNode);
    if (kind == "ptr") { return LLVMPointerTypeInContext(ctx, 0); }
    if (kind == "i64") { return LLVMIntTypeInContext(ctx, 64); }
    if (kind == "i32") { return LLVMInt32TypeInContext(ctx); }
    if (kind == "bool") { return LLVMInt1TypeInContext(ctx); }
    if (kind != "record") { return null; }
    let count = elite_ir_field_count(typeNode);
    if (count < 1) { return null; }
    let name = elite_ir_name(typeNode);
    let existing = LLVMGetTypeByName2(ctx, name);
    if (existing != null) {
        if (LLVMIsOpaqueStruct(existing) != 0) { return null; }
        return existing;
    }
    let record = LLVMStructCreateNamed(ctx, name);
    let fields = new Handle[count];
    defer delete[] fields;
    for (let i = 0; i < count; i++) {
        let field = storageType(ctx, elite_ir_type(typeNode, i));
        if (field == null) { return null; }
        fields[i].value = field;
    }
    LLVMStructSetBody(record, &fields[0].value, count, 0);
    return record;
}

@private func planABI(ctx: *Void, module: *Void, node: *Void, plan: [ABIArg;]) -> Int {
    let abi = elite_ir_c_abi(node);
    let layout = LLVMGetModuleDataLayout(module);
    let gp = 0;
    let count = 0;
    for (let i = 0; i < len(plan); i++) {
        let t = elite_ir_type(node, i);
        let ty = storageType(ctx, t);
        if (ty == null) { return -1; }
        let kind = elite_ir_op(t);
        let arg = ABIArg(ty, ty, null, false, count, abi != 0 && kind == "bool");
        if (abi != 0 && kind == "record") {
            if (abi < 0) { return -1; }
            let bytes = LLVMABISizeOfType(layout, ty);
            if (bytes < Int64(1)) { return -1; }
            // All supported fields are INTEGER class. A two-register argument
            // must fit in its entirety or leave the remaining register free.
            if (bytes > Int64(16) || (i > 0 && bytes > Int64(8) && gp > 4)) {
                arg.indirect = true;
                arg.first = LLVMPointerTypeInContext(ctx, 0);
            } else if (bytes > Int64(8)) {
                arg.first = LLVMIntTypeInContext(ctx, 64);
                arg.second = LLVMIntTypeInContext(ctx, (Int(bytes) - 8) * 8);
            } else {
                arg.first = LLVMIntTypeInContext(ctx, Int(bytes) * 8);
            }
        }
        plan[i] = arg;
        if (i == 0) {
            // The hidden result pointer occupies the first GP register.
            if (arg.indirect) { gp++; count++; }
        } else {
            count++;
            if (!arg.indirect) { gp++; }
            if (arg.second != null) { gp++; count++; }
        }
    }
    return count;
}

@private func resultType(ctx: *Void, result: ABIArg) -> *Void {
    if (result.indirect) { return LLVMVoidTypeInContext(ctx); }
    if (result.second == null) { return result.first; }
    let fields = new Handle[2];
    defer delete[] fields;
    fields[0].value = result.first;
    fields[1].value = result.second;
    return LLVMStructTypeInContext(ctx, &fields[0].value, 2, 0);
}

// Address the second eightbyte directly. A padded LLVM pair can be larger
// than the source record, so never load or store that pair as a whole.
@private func highAddress(e: *Emitter, ptr: *Void) -> *Void {
    let one = LLVMConstInt(e.i32, Int64(1), 0);
    return LLVMBuildGEP2(e.builder, LLVMIntTypeInContext(e.ctx, 64), ptr, &one, 1, "high");
}

@private func scratch(e: *Emitter, ty: *Void) -> *Void {
    let ptr = LLVMBuildAlloca(e.alloc, ty, "abi");
    LLVMSetAlignment(ptr, 8);
    return ptr;
}

@private func encode(e: *Emitter, arg: ABIArg, value: *Void) -> *Void {
    if (arg.first == arg.storage) { return value; }
    let ptr = scratch(e, arg.storage);
    LLVMBuildStore(e.builder, value, ptr);
    if (arg.indirect) { return ptr; }
    let low = LLVMBuildLoad2(e.builder, arg.first, ptr, "low");
    if (arg.second == null) { return low; }
    let high = LLVMBuildLoad2(e.builder, arg.second, highAddress(e, ptr), "high");
    let pair = LLVMGetUndef(resultType(e.ctx, arg));
    pair = LLVMBuildInsertValue(e.builder, pair, low, 0, "pair");
    return LLVMBuildInsertValue(e.builder, pair, high, 1, "pair");
}

@private func decode(e: *Emitter, arg: ABIArg, low: *Void, high: *Void) -> *Void {
    if (arg.first == arg.storage) { return low; }
    if (arg.indirect) { return LLVMBuildLoad2(e.builder, arg.storage, low, "indirect"); }
    let ptr = scratch(e, arg.storage);
    LLVMBuildStore(e.builder, low, ptr);
    if (arg.second != null) { LLVMBuildStore(e.builder, high, highAddress(e, ptr)); }
    return LLVMBuildLoad2(e.builder, arg.storage, ptr, "record");
}

@private func emitRecord(e: *Emitter, node: *Void) -> *Void {
    let record = elite_ir_type(node, 0);
    let ty = storageType(e.ctx, record);
    if (ty == null) { return null; }
    let result = LLVMGetUndef(ty);
    let count = elite_ir_field_count(record);
    for (let i = 0; i < count; i++) {
        let value = emitValue(e, elite_ir_operand(node, i));
        if (value == null) { return null; }
        result = LLVMBuildInsertValue(e.builder, result, value, i, "record");
    }
    return result;
}

// Evaluate once and trap before dereferencing or evaluating callback arguments.
@private func checkedPointer(e: *Emitter, node: *Void) -> *Void {
    return guardPointer(e, emitValue(e, node));
}

@private func guardPointer(e: *Emitter, ptr: *Void) -> *Void {
    if (ptr == null) { return null; }
    let valid = LLVMBuildICmp(e.builder, 33, ptr, LLVMConstNull(LLVMTypeOf(ptr)), "nonnull");
    guardCondition(e, valid);
    return ptr;
}

@private func guardCondition(e: *Emitter, valid: *Void) -> Void {
    let ok = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "nonnull");
    let fail = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "null");
    LLVMBuildCondBr(e.builder, valid, ok, fail);
    LLVMPositionBuilderAtEnd(e.builder, fail);
    let trap = LLVMGetNamedFunction(e.module, "llvm.trap");
    if (trap == null) {
        let ty = LLVMFunctionType(LLVMVoidTypeInContext(e.ctx), null, 0, 0);
        trap = LLVMAddFunction(e.module, "llvm.trap", ty);
    }
    LLVMBuildCall2(e.builder, LLVMGlobalGetValueType(trap), trap, null, 0, "");
    LLVMBuildUnreachable(e.builder);
    LLVMPositionBuilderAtEnd(e.builder, ok);
}

// Keep the element type even with opaque LLVM pointers. Raw pointers have
// no bounds, so do not use an inbounds GEP. Widen before negating INT_MIN.
@private func advancePointer(e: *Emitter, base: *Void, ptr: *Void, offset: *Void, subtract: Bool) -> *Void {
    let element = storageType(e.ctx, elite_ir_pointee(base));
    if (element == null || offset == null || guardPointer(e, ptr) == null) { return null; }
    let wide = LLVMIntTypeInContext(e.ctx, 64);
    let index = LLVMBuildIntCast2(e.builder, offset, wide, 1, "offset");
    if (subtract) { index = LLVMBuildSub(e.builder, LLVMConstNull(wide), index, "back"); }
    return LLVMBuildGEP2(e.builder, element, ptr, &index, 1, "shifted");
}

@private func updatePointer(e: *Emitter, node: *Void, op: String) -> *Void {
    let place = elite_ir_place(node);
    let slot = addressOf(e, place);
    if (slot == null) { return null; }
    let old = LLVMBuildLoad2(e.builder, LLVMPointerTypeInContext(e.ctx, 0), slot, "old");
    let post = op == "postAdvance" || op == "postRetreat";
    let offset = LLVMConstInt(e.i32, Int64(1), 0);
    if (!post) { offset = emitValue(e, elite_ir_operand(node, 0)); }
    let next = advancePointer(e, place, old, offset, op == "postRetreat" || op == "retreatAssign");
    if (next == null) { return null; }
    LLVMBuildStore(e.builder, next, slot);
    if (post) { return old; }
    return next;
}

@private func addressOf(e: *Emitter, place: *Void) -> *Void {
    if (place == null) { return null; }
    let kind = elite_ir_op(place);
    if (kind == "deref") { return checkedPointer(e, elite_ir_operand(place, 0)); }
    if (kind == "field") {
        let base = elite_ir_operand(place, 0);
        let ptr = addressOf(e, base);
        let index = elite_ir_field_index(place);
        let ty = storageType(e.ctx, elite_ir_type(base, 0));
        if (ptr == null || index < 0 || ty == null) { return null; }
        return LLVMBuildStructGEP2(e.builder, ty, ptr, index, "field");
    }
    if (kind == "index") {
        let base = addressOf(e, elite_ir_operand(place, 0));
        let element = storageType(e.ctx, elite_ir_array_element(place));
        if (base == null || element == null) { return null; }
        let ptr = LLVMBuildLoad2(e.builder, LLVMPointerTypeInContext(e.ctx, 0), base, "array");
        if (guardPointer(e, ptr) == null) { return null; }
        let raw = emitValue(e, elite_ir_operand(place, 1));
        if (raw == null) { return null; }
        let wide = LLVMIntTypeInContext(e.ctx, 64);
        let index = LLVMBuildIntCast2(e.builder, raw, wide, 1, "index");
        let length = LLVMBuildLoad2(e.builder, wide, ptr, "length");
        let valid = LLVMBuildICmp(e.builder, 36, index, length, "inBounds");
        guardCondition(e, valid);
        let offset = LLVMConstInt(wide, Int64(16), 0);
        let data = LLVMBuildGEP2(e.builder, LLVMIntTypeInContext(e.ctx, 8), ptr, &offset, 1, "data");
        return LLVMBuildGEP2(e.builder, element, data, &index, 1, "element");
    }
    if (kind == "temporary") {
        let value = emitValue(e, elite_ir_operand(place, 0));
        if (value == null) { return null; }
        let ptr = LLVMBuildAlloca(e.alloc, LLVMTypeOf(value), "temporary");
        LLVMBuildStore(e.builder, value, ptr);
        return ptr;
    }
    let key = elite_ir_binding(place);
    if (key == null) { return null; }
    let slot = e.slots;
    while (slot != null && slot.key != key) { slot = slot.next; }
    if (slot == null) { return null; }
    return slot.address;
}

@private func attribute(target: *Void, isCall: Bool, index: Int, attr: *Void) -> Void {
    if (isCall) { LLVMAddCallSiteAttribute(target, index, attr); }
    else { LLVMAddAttributeAtIndex(target, index, attr); }
}

@private func applyABI(ctx: *Void, plan: [ABIArg;], target: *Void, isCall: Bool) -> Void {
    for (let i = 0; i < len(plan); i++) {
        let arg = plan[i];
        let index = arg.offset + 1;
        if (arg.indirect) {
            let kind = LLVMGetEnumAttributeKindForName("sret", Int64(4));
            if (i != 0) {
                kind = LLVMGetEnumAttributeKindForName("byval", Int64(5));
                let align = LLVMGetEnumAttributeKindForName("align", Int64(5));
                attribute(target, isCall, index, LLVMCreateEnumAttribute(ctx, align, Int64(8)));
            }
            attribute(target, isCall, index, LLVMCreateTypeAttribute(ctx, kind, arg.storage));
        } else if (arg.zeroExtend) {
            if (i == 0) { index = 0; }
            let kind = LLVMGetEnumAttributeKindForName("zeroext", Int64(7));
            attribute(target, isCall, index, LLVMCreateEnumAttribute(ctx, kind, Int64(0)));
        }
    }
}

// Opaque function pointers carry no LLVM signature. Use the same ABI
// expansion for declarations and indirect call sites.
@private func abiSignature(ctx: *Void, plan: [ABIArg;], count: Int) -> *Void {
    let params = new Handle[count + 1];
    defer delete[] params;
    if (plan[0].indirect) { params[0].value = plan[0].first; }
    for (let i = 1; i < len(plan); i++) {
        let arg = plan[i];
        params[arg.offset].value = arg.first;
        if (arg.second != null) { params[arg.offset + 1].value = arg.second; }
    }
    return LLVMFunctionType(resultType(ctx, plan[0]), &params[0].value, count, 0);
}

@private func declareFunction(ctx: *Void, module: *Void, decl: *Void, arity: Int) -> Bool {
    let plan = new ABIArg[arity + 1];
    defer delete[] plan;
    let count = planABI(ctx, module, decl, plan);
    if (count < 0) { return false; }
    let signature = abiSignature(ctx, plan, count);
    let fn = LLVMAddFunction(module, elite_ir_name(decl), signature);
    applyABI(ctx, plan, fn, false);
    return true;
}

@private func emitCall(e: *Emitter, node: *Void) -> *Void {
    let callee = elite_ir_callee(node);
    let target: *Void = null;
    if (callee == null) { target = LLVMGetNamedFunction(e.module, elite_ir_name(node)); }
    else { target = checkedPointer(e, callee); }
    let arity = elite_ir_arity(node);
    if (target == null || arity < 0) { return null; }
    let plan = new ABIArg[arity + 1];
    defer delete[] plan;
    let count = planABI(e.ctx, e.module, node, plan);
    if (count < 0) { return null; }
    let args = new Handle[count + 1];
    defer delete[] args;
    let result = plan[0];
    if (result.indirect) { args[0].value = scratch(e, result.storage); }
    for (let i = 1; i <= arity; i++) {
        let value = emitValue(e, elite_ir_operand(node, i - 1));
        if (value == null) { return null; }
        let arg = plan[i];
        let packed = encode(e, arg, value);
        if (arg.second == null) { args[arg.offset].value = packed; }
        else {
            args[arg.offset].value = LLVMBuildExtractValue(e.builder, packed, 0, "low");
            args[arg.offset + 1].value = LLVMBuildExtractValue(e.builder, packed, 1, "high");
        }
    }
    let signature = abiSignature(e.ctx, plan, count);
    let name = "call";
    if (result.indirect) { name = ""; }
    let call = LLVMBuildCall2(e.builder, signature, target, &args[0].value, count, name);
    applyABI(e.ctx, plan, call, true);
    if (result.indirect) { return decode(e, result, args[0].value, null); }
    if (result.second == null) { return decode(e, result, call, null); }
    let low = LLVMBuildExtractValue(e.builder, call, 0, "low");
    let high = LLVMBuildExtractValue(e.builder, call, 1, "high");
    return decode(e, result, low, high);
}

@private func emitLogical(e: *Emitter, node: *Void, conjunction: Bool) -> *Void {
    let left = emitValue(e, elite_ir_operand(node, 0));
    if (left == null) { return null; }
    let skip = LLVMGetInsertBlock(e.builder);
    let rhs = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "rhs");
    let join = LLVMAppendBasicBlockInContext(e.ctx, e.fn, "logical.end");
    if (conjunction) { LLVMBuildCondBr(e.builder, left, rhs, join); }
    else { LLVMBuildCondBr(e.builder, left, join, rhs); }
    LLVMPositionBuilderAtEnd(e.builder, rhs);
    let right = emitValue(e, elite_ir_operand(node, 1));
    if (right == null) { return null; }
    let evaluated = LLVMGetInsertBlock(e.builder);
    LLVMBuildBr(e.builder, join);
    LLVMPositionBuilderAtEnd(e.builder, join);
    let phi = LLVMBuildPhi(e.builder, LLVMInt1TypeInContext(e.ctx), "logical");
    LLVMAddIncoming(phi, &left, &skip, 1);
    LLVMAddIncoming(phi, &right, &evaluated, 1);
    return phi;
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
    let result = LLVMBuildPhi(e.builder, LLVMTypeOf(first), "choice");
    LLVMAddIncoming(result, &first, &left, 1);
    LLVMAddIncoming(result, &second, &right, 1);
    return result;
}

@private func emitValue(e: *Emitter, node: *Void) -> *Void {
    if (node == null) { return null; }
    let op = elite_ir_op(node);
    if (op == "address") { return addressOf(e, elite_ir_place(node)); }
    if (op == "function") { return LLVMGetNamedFunction(e.module, elite_ir_name(node)); }
    if (op == "null") { return LLVMConstNull(LLVMPointerTypeInContext(e.ctx, 0)); }
    if (op == "readonlyPointer") { return emitValue(e, elite_ir_operand(node, 0)); }
    if (op == "allocate") {
        let ty = storageType(e.ctx, elite_ir_allocated_type(node));
        if (ty == null) { return null; }
        let word = LLVMIntTypeInContext(e.ctx, 64);
        let params = new Handle[2];
        defer delete[] params;
        params[0] = Handle(word);
        params[1] = Handle(word);
        let fn = LLVMGetNamedFunction(e.module, "calloc");
        if (fn == null) { fn = LLVMAddFunction(e.module, "calloc", LLVMFunctionType(LLVMPointerTypeInContext(e.ctx, 0), &params[0].value, 2, 0)); }
        let args = new Handle[2];
        defer delete[] args;
        args[0] = Handle(LLVMConstInt(word, Int64(1), 0));
        let size = LLVMABISizeOfType(LLVMGetModuleDataLayout(e.module), ty);
        if (size == 0) { return null; }
        let bytes = LLVMConstInt(word, size, 0);
        let count: *Void = null;
        if (elite_ir_allocation_rank(node) == 1) {
            let raw = emitValue(e, elite_ir_operand(node, 1));
            if (raw == null) { return null; }
            count = LLVMBuildIntCast2(e.builder, raw, word, 1, "count");
            let limit = LLVMConstInt(word, (Int64(9223372036854775807) - Int64(16)) / size, 0);
            let valid = LLVMBuildICmp(e.builder, 37, count, limit, "validLength");
            guardCondition(e, valid);
            bytes = LLVMBuildAdd(e.builder, LLVMBuildMul(e.builder, count, LLVMConstInt(word, size, 0), "payload"), LLVMConstInt(word, Int64(16), 0), "bytes");
        }
        args[1] = Handle(bytes);
        let ptr = LLVMBuildCall2(e.builder, LLVMGlobalGetValueType(fn), fn, &args[0].value, 2, "allocated");
        if (guardPointer(e, ptr) == null) { return null; }
        if (elite_ir_allocation_rank(node) == 1) {
            LLVMBuildStore(e.builder, count, ptr);
            let one = LLVMConstInt(word, Int64(1), 0);
            let extent = LLVMBuildGEP2(e.builder, word, ptr, &one, 1, "extent");
            LLVMBuildStore(e.builder, count, extent);
        }
        let initial = elite_ir_operand(node, 0);
        if (initial != null) {
            let value = emitValue(e, initial);
            if (value == null) { return null; }
            LLVMBuildStore(e.builder, value, ptr);
        }
        return ptr;
    }
    if (op == "true") { return LLVMConstInt(LLVMInt1TypeInContext(e.ctx), Int64(1), 0); }
    if (op == "false") { return LLVMConstInt(LLVMInt1TypeInContext(e.ctx), Int64(0), 0); }
    if (op == "read" || op == "assign" || op == "increment" || op == "decrement") {
        let place = elite_ir_place(node);
        let address = addressOf(e, place);
        if (address == null) { return null; }
        let ty = storageType(e.ctx, elite_ir_type(place, 0));
        if (ty == null) { return null; }
        if (op == "assign") {
            let value = emitValue(e, elite_ir_operand(node, 0));
            if (value == null) { return null; }
            LLVMBuildStore(e.builder, value, address);
            return value;
        }
        let old = LLVMBuildLoad2(e.builder, ty, address, "value");
        if (op == "read") { return old; }
        let one = LLVMConstInt(e.i32, Int64(1), 0);
        let updated = old;
        if (op == "increment") { updated = LLVMBuildAdd(e.builder, old, one, "inc"); }
        else { updated = LLVMBuildSub(e.builder, old, one, "dec"); }
        LLVMBuildStore(e.builder, updated, address);
        return old;
    }
    if (op == "integer" || op == "signedCast") {
        let ty = storageType(e.ctx, elite_ir_type(node, 0));
        if (op == "integer") { return LLVMConstInt(ty, elite_ir_integer(node), 1); }
        let input = emitValue(e, elite_ir_operand(node, 0));
        if (input == null) { return null; }
        return LLVMBuildIntCast2(e.builder, input, ty, 1, "cast");
    }
    if (op == "postAdvance" || op == "postRetreat" || op == "advanceAssign" || op == "retreatAssign") {
        return updatePointer(e, node, op);
    }
    if (op == "construct") { return emitRecord(e, node); }
    if (op == "conditional") { return emitChoice(e, node); }
    if (op == "block") { return emitValue(e, elite_ir_operand(node, 0)); }
    if (op == "call" || op == "indirect") { return emitCall(e, node); }
    if (op == "and" || op == "or") { return emitLogical(e, node, op == "and"); }
    if (op == "not") {
        let operand = emitValue(e, elite_ir_operand(node, 0));
        if (operand == null) { return null; }
        return LLVMBuildNot(e.builder, operand, "not");
    }
    if (op == "unsupported") { return null; }
    let a = emitValue(e, elite_ir_operand(node, 0));
    if (a == null) { return null; }
    let b = emitValue(e, elite_ir_operand(node, 1));
    if (b == null) { return null; }
    if (op == "advance" || op == "retreat") {
        return advancePointer(e, node, a, b, op == "retreat");
    }
    if (op == "offsetFirst") { return advancePointer(e, node, b, a, false); }
    if (op == "distance") {
        let element = storageType(e.ctx, elite_ir_pointee(elite_ir_operand(node, 0)));
        if (element == null || guardPointer(e, a) == null || guardPointer(e, b) == null) { return null; }
        let diff = LLVMBuildPtrDiff2(e.builder, element, a, b, "distance");
        return LLVMBuildIntCast2(e.builder, diff, LLVMIntTypeInContext(e.ctx, 64), 1, "count");
    }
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
        let ty = storageType(e.ctx, elite_ir_type(node, 0));
        if (ty == null) { return false; }
        let address = LLVMBuildAlloca(e.alloc, ty, "local");
        e.slots = new Slot(elite_ir_binding(node), address, e.slots);
        if (input == null) { return true; }
        let init = emitValue(e, input);
        if (init == null) { return false; }
        LLVMBuildStore(e.builder, init, address);
        return true;
    }
    if (kind == "expression") { return emitValue(e, input) != null; }
    if (kind == "free") {
        let ptr = emitValue(e, input);
        if (ptr == null) { return false; }
        let param = Handle(LLVMPointerTypeInContext(e.ctx, 0));
        let fn = LLVMGetNamedFunction(e.module, "free");
        if (fn == null) { fn = LLVMAddFunction(e.module, "free", LLVMFunctionType(LLVMVoidTypeInContext(e.ctx), &param.value, 1, 0)); }
        let arg = Handle(ptr);
        LLVMBuildCall2(e.builder, LLVMGlobalGetValueType(fn), fn, &arg.value, 1, "");
        return true;
    }
    if (kind == "return") {
        let result = emitValue(e, input);
        if (result == null || !clean(e, node)) { return false; }
        if (e.result.indirect) {
            LLVMBuildStore(e.builder, result, LLVMGetParam(e.fn, 0));
            LLVMBuildRetVoid(e.builder);
        } else {
            LLVMBuildRet(e.builder, encode(e, e.result, result));
        }
        return true;
    }
    return false;
}

@private func bindParameters(e: *Emitter, plan: [ABIArg;]) -> Void {
    for (let i = 1; i < len(plan); i++) {
        let arg = plan[i];
        let low = LLVMGetParam(e.fn, arg.offset);
        let high: *Void = null;
        if (arg.second != null) { high = LLVMGetParam(e.fn, arg.offset + 1); }
        let value = decode(e, arg, low, high);
        let address = LLVMBuildAlloca(e.alloc, arg.storage, "param");
        LLVMBuildStore(e.builder, value, address);
        e.slots = new Slot(elite_ir_parameter(e.decl, i - 1), address, e.slots);
    }
}

// The caller discards the entire output module on failure.
func elite_lower_module(source: *Void, ctx: *Void, module: *Void, builder: *Void) -> Int {
    let i32 = LLVMInt32TypeInContext(ctx);
    let count = 0;
    while (true) {
        let decl = elite_ir_member(source, count);
        if (decl == null) { break; }
        count++;
        if (elite_ir_op(decl) == "record") {
            if (storageType(ctx, decl) == null) { return 4; }
            continue;
        }
        let arity = elite_ir_arity(decl);
        if (arity < 0) { return 1; }
        let name = elite_ir_name(decl);
        if (LLVMGetNamedFunction(module, name) != null) { return 2; }
        if (!declareFunction(ctx, module, decl, arity)) { return 1; }
    }
    for (let i = 0; i < count; i++) {
        let item = elite_ir_member(source, i);
        if (elite_ir_op(item) == "record") { continue; }
        let fn = LLVMGetNamedFunction(module, elite_ir_name(item));
        // Emit all stack slots in a dedicated entry block, including loop locals.
        let plan = new ABIArg[elite_ir_arity(item) + 1];
        defer delete[] plan;
        if (planABI(ctx, module, item, plan) < 0) { return 1; }
        let alloc = LLVMCreateBuilderInContext(ctx);
        let e = Emitter(ctx, module, builder, fn, item, plan[0], i32, alloc, null, null);
        LLVMPositionBuilderAtEnd(alloc, LLVMAppendBasicBlockInContext(ctx, fn, "entry"));
        let start = LLVMAppendBasicBlockInContext(ctx, fn, "start");
        LLVMPositionBuilderAtEnd(builder, start);
        bindParameters(&e, plan);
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
