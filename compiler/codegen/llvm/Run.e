import std.io;

func elite_init_native_target() -> Int;
func elite_call_main(address: Int64, first: Int) -> Int;
func LLVMOrcCreateNewThreadSafeContextFromLLVMContext(ctx: *Void) -> *Void;
func LLVMOrcDisposeThreadSafeContext(ctx: *Void) -> Void;
func LLVMOrcCreateNewThreadSafeModule(m: *Void, ctx: *Void) -> *Void;
func LLVMCloneModule(m: *Void) -> *Void;
func LLVMOrcCreateLLJIT(jit: **Void, builder: *Void) -> *Void;
func LLVMOrcDisposeLLJIT(jit: *Void) -> *Void;
func LLVMOrcLLJITGetMainJITDylib(jit: *Void) -> *Void;
func LLVMOrcLLJITGetGlobalPrefix(jit: *Void) -> Int8;
func LLVMOrcCreateDynamicLibrarySearchGeneratorForPath(generator: **Void, path: String, prefix: Int8, filter: *Void, context: *Void) -> *Void;
func LLVMOrcJITDylibAddGenerator(dylib: *Void, generator: *Void) -> Void;
func LLVMOrcLLJITGetTripleString(jit: *Void) -> String;
func LLVMOrcLLJITGetDataLayoutStr(jit: *Void) -> String;
func LLVMSetTarget(m: *Void, triple: String) -> Void;
func LLVMSetDataLayout(m: *Void, layout: String) -> Void;
func LLVMOrcLLJITAddLLVMIRModule(jit: *Void, dylib: *Void, module: *Void) -> *Void;
func LLVMOrcLLJITLookup(jit: *Void, address: *Int64, name: String) -> *Void;
func LLVMGetErrorMessage(error: *Void) -> String;
func LLVMDisposeErrorMessage(message: String) -> Void;

@private func jitFailed(error: *Void) -> Bool {
    if (error == null) { return false; }
    let message = LLVMGetErrorMessage(error);
    eprintln(message);
    LLVMDisposeErrorMessage(message);
    return true;
}

@private func disposeJit(jit: *Void) -> Void {
    jitFailed(LLVMOrcDisposeLLJIT(jit));
}

func runScalar(m: *Void, shared: *Void, library: String, firstArg: Int) -> Int {
    if (elite_init_native_target() != 0) { eprintln("LLVM native target unavailable"); return 1; }
    let jit: *Void = null;
    if (jitFailed(LLVMOrcCreateLLJIT(&jit, null))) { return 1; }
    defer disposeJit(jit);
    let dylib = LLVMOrcLLJITGetMainJITDylib(jit);
    if (library != "") {
        let generator: *Void = null;
        if (jitFailed(LLVMOrcCreateDynamicLibrarySearchGeneratorForPath(&generator, library,
            LLVMOrcLLJITGetGlobalPrefix(jit), null, null))) { return 1; }
        LLVMOrcJITDylibAddGenerator(dylib, generator);
    }
    LLVMSetTarget(m, LLVMOrcLLJITGetTripleString(jit));
    LLVMSetDataLayout(m, LLVMOrcLLJITGetDataLayoutStr(jit));
    // ORC consumes the clone even on failure. The caller retains the original module.
    let module = LLVMOrcCreateNewThreadSafeModule(LLVMCloneModule(m), shared);
    if (jitFailed(LLVMOrcLLJITAddLLVMIRModule(jit, dylib, module))) { return 1; }
    let address: Int64 = 0;
    if (jitFailed(LLVMOrcLLJITLookup(jit, &address, "main"))) { return 1; }
    return elite_call_main(address, firstArg);
}
