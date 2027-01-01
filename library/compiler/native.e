// The host toolchain consumes textual LLVM IR and publishes the linked file.
@private func elite_build_executable(ir: String, path: String) -> Int;

func buildExecutable(ir: String, output: String) -> Bool {
    return elite_build_executable(ir, output) == 0;
}
