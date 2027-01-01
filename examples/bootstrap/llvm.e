// LLVM 23 handles are borrowed unless created here.
func LLVMContextCreate() -> *Void;
func LLVMContextDispose(ctx: *Void) -> Void;
func LLVMModuleCreateWithNameInContext(name: String, ctx: *Void) -> *Void;
func LLVMDisposeModule(m: *Void) -> Void;
func LLVMCreateBuilderInContext(ctx: *Void) -> *Void;
func LLVMDisposeBuilder(b: *Void) -> Void;
func LLVMInt32TypeInContext(ctx: *Void) -> *Void;
func LLVMFunctionType(result: *Void, args: **Void, count: Int, variadic: Int) -> *Void;
func LLVMAddFunction(m: *Void, name: String, ty: *Void) -> *Void;
func LLVMAppendBasicBlockInContext(ctx: *Void, fn: *Void, name: String) -> *Void;
func LLVMPositionBuilderAtEnd(b: *Void, block: *Void) -> Void;
func LLVMConstInt(ty: *Void, value: Int64, extend: Int) -> *Void;
func LLVMGetParam(fn: *Void, index: Int) -> *Void;
func LLVMBuildICmp(b: *Void, predicate: Int, left: *Void, right: *Void, name: String) -> *Void;
func LLVMBuildCondBr(b: *Void, test: *Void, yes: *Void, no: *Void) -> *Void;
func LLVMBuildBr(b: *Void, dest: *Void) -> *Void;
func LLVMBuildPhi(b: *Void, ty: *Void, name: String) -> *Void;
func LLVMAddIncoming(phi: *Void, values: **Void, blocks: **Void, count: Int) -> Void;
func LLVMBuildAdd(b: *Void, left: *Void, right: *Void, name: String) -> *Void;
func LLVMBuildCall2(b: *Void, ty: *Void, fn: *Void, args: **Void, count: Int, name: String) -> *Void;
func LLVMBuildRet(b: *Void, value: *Void) -> *Void;
func LLVMVerifyModule(m: *Void, action: Int, message: **Int8) -> Int;
func LLVMPrintModuleToString(m: *Void) -> *Int8;
func LLVMDisposeMessage(message: *Int8) -> Void;
func puts(text: *Int8) -> Int;

func verify(m: *Void, expectError: Bool) -> Bool {
    let message: *Int8 = null;
    // LLVMReturnStatusAction keeps invalid input from aborting the compiler.
    let invalid = LLVMVerifyModule(m, 2, &message) != 0;
    let ok = invalid == expectError && (!invalid || message != null);
    if (message != null) {
        if (!ok) { puts(message); }
        LLVMDisposeMessage(message);
    }
    return ok;
}

// Lower an integer conditional to a function with two predecessors.
struct Choice { let key: Int; let yes: Int; let no: Int; }

func lowerChoice(ctx: *Void, m: *Void, b: *Void, signature: *Void, choice: Choice) -> *Void {
    let i32 = LLVMInt32TypeInContext(ctx);
    let fn = LLVMAddFunction(m, "choose", signature);
    let start = LLVMAppendBasicBlockInContext(ctx, fn, "entry");
    let yes = LLVMAppendBasicBlockInContext(ctx, fn, "yes");
    let no = LLVMAppendBasicBlockInContext(ctx, fn, "no");
    let merge = LLVMAppendBasicBlockInContext(ctx, fn, "merge");
    LLVMPositionBuilderAtEnd(b, start);
    let key = LLVMConstInt(i32, Int64(choice.key), 0);
    // LLVMIntEQ
    let test = LLVMBuildICmp(b, 32, LLVMGetParam(fn, 0), key, "matches");
    LLVMBuildCondBr(b, test, yes, no);
    LLVMPositionBuilderAtEnd(b, yes);
    LLVMBuildBr(b, merge);
    LLVMPositionBuilderAtEnd(b, no);
    LLVMBuildBr(b, merge);
    LLVMPositionBuilderAtEnd(b, merge);
    let phi = LLVMBuildPhi(b, i32, "result");
    let first = LLVMConstInt(i32, Int64(choice.yes), 0);
    let second = LLVMConstInt(i32, Int64(choice.no), 0);
    LLVMAddIncoming(phi, &first, &yes, 1);
    LLVMAddIncoming(phi, &second, &no, 1);
    LLVMBuildRet(b, phi);
    return fn;
}

func generate(ctx: *Void, m: *Void, b: *Void) -> Int {
    let i32 = LLVMInt32TypeInContext(ctx);
    let unary = LLVMFunctionType(i32, &i32, 1, 0);
    let choose = lowerChoice(ctx, m, b, unary, Choice(7, 19, 23));
    let signature = LLVMFunctionType(i32, null, 0, 0);
    let entry = LLVMAddFunction(m, "main", signature);
    LLVMPositionBuilderAtEnd(b, LLVMAppendBasicBlockInContext(ctx, entry, "entry"));
    if (!verify(m, true)) { return 1; }
    let matched = LLVMConstInt(i32, Int64(7), 0);
    let other = LLVMConstInt(i32, Int64(8), 0);
    let a = LLVMBuildCall2(b, unary, choose, &matched, 1, "a");
    let c = LLVMBuildCall2(b, unary, choose, &other, 1, "c");
    LLVMBuildRet(b, LLVMBuildAdd(b, a, c, "sum"));
    if (!verify(m, false)) { return 2; }
    let text = LLVMPrintModuleToString(m);
    let status = puts(text);
    LLVMDisposeMessage(text);
    if (status < 0) { return 3; }
    return 0;
}

func main() -> Int {
    let ctx = LLVMContextCreate();
    let m = LLVMModuleCreateWithNameInContext("bootstrap", ctx);
    let b = LLVMCreateBuilderInContext(ctx);
    let status = generate(ctx, m, b);
    LLVMDisposeBuilder(b);
    LLVMDisposeModule(m);
    LLVMContextDispose(ctx);
    return status;
}
