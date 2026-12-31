Elite
=================

[Elite 语言与编译体系设计草案（0.3 合并讨论稿）](doc/Elite-design.md)

[专题 01–07、子系统设计与对照实验](doc/design/README.md)

[历次助手回复原文（按时间顺序）](doc/Elite-replies.md)

## Build and test

Use CMake 3.20 or newer and a C++20 compiler. With testing enabled (the
default), CMake uses Git to fetch a pinned revision of ZeroErr.

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build --config Release
ctest --test-dir build -C Release --output-on-failure
```

Configure with `-DBUILD_TESTING=OFF` to skip tests and the ZeroErr download.

## LLVM CodeGen

The optional `EliteCodeGen` target requires LLVM 23.1 development files.
To build and test it with a versioned LLVM installation, run

```sh
cmake -S . -B build -DELITE_BUILD_CODEGEN=ON -DLLVM_DIR="$(llvm-config-23 --cmakedir)"
cmake --build build --config Release
ctest --test-dir build -C Release --output-on-failure
```

Link against `EliteCodeGen`. The AST overloads of `emitIR` run `IRTranslate`
before lowering. `Int` maps to i32 and `Int64` maps to i64. Programs get an
`i32 @main()` entry point with a default return of zero.

### Building C functions from typed IR

```cpp
#include "Elite/CodeGen/CFunction.h"
#include "Elite/CodeGen/CodeGen.h"

std::string example() {
    using namespace Elite;
    IR::IRContext ctx;
    IR::IRBuilder ir(ctx);
    const auto& owner = ctx.create<IR::ModuleSymbol>({}, "example");
    const auto& i32 = ir.types.integer(32);
    CodeGen::CFunction inc(ctx, owner, "inc", i32, {{"x", i32}});
    const auto& sum = ir.binary(IR::BinaryOp::Add, inc.argument(0), ir.integer(i32, 1));
    const auto& fn = inc.define({&inc.ret(sum)});
    const auto& module = ctx.create<IR::Module>({}, owner, IR::Declarations{&fn});
    return CodeGen::emitIR(module);
}
```

Use `external()` for a prototype, `call({&arg})` for a typed call and
`parameter(i)` for a parameter place. Include exactly one declaration or
definition per symbol in the module. Functions can call later definitions.
The IR context owns the nodes. `CodeGen::lower(module, llvmContext)` returns
a verified LLVM module that can outlive the input IR. Keep the LLVM context
alive until the LLVM module is destroyed.

The backend handles fixed signatures, void, Bool, signed and unsigned
8/16/32/64-bit integers, float and double, opaque pointers and references.
String literals use NUL-terminated storage. It supports local storage, direct
and indirect calls, numeric conversions, short-circuit logic, branches,
while/for loops, break and continue. Aggregate ABI lowering, variadic calls,
exceptions and dynamic dispatch are outside this subset.

On native Linux with LLVM 23 llc and a C compiler, the CInterop test compiles
[generated IR](test/CInterop.cpp) to an object and links and runs a
[C caller](test/CInterop.c). Narrow integer ABI attributes have been tested
on Linux x86-64.
