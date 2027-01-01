#include "stdlib_api.h"
#include <llvm-c/Target.h>
#include <vector>

// The native target helpers are inline in llvm-c/Target.h.
extern "C" int32_t elite_init_native_target() {
    return LLVMInitializeNativeTarget() || LLVMInitializeNativeAsmPrinter();
}

// Invoke the verified i32 () entry with only the arguments following "--".
extern "C" int32_t elite_call_main(uint64_t address, int32_t first) {
    std::vector<char*> args;
    if (first < 0 || first > elite_arg_count()) return 1;
    for (int32_t i = first; i < elite_arg_count(); ++i)
        args.push_back(const_cast<char*>(elite_arg(i)));
    const auto count = static_cast<int32_t>(args.size());
    args.push_back(nullptr);
    elite_set_args(count, args.data());
    auto result = reinterpret_cast<int32_t (*)()>(address)();
    elite_set_args(0, nullptr);
    return result;
}
