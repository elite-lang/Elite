# Elite compiler and JIT guide

[Back to Elite](../README.md)

Run commands from the repository root after [building Elite](../README.md#build-and-test). The examples assume an LLVM-enabled build in `build`.

## Run Elite source

After building with LLVM enabled, run trusted source in the current process.
The process exit status is the program's Int return value.

```sh
build/bin/elite --run examples/sum.e
echo $?  # 42
build/bin/elite --run test/fixtures/packages/app
echo $?  # 12
build/bin/elite --emit-llvm examples/sum.e > sum.ll
build/bin/elite-jit sum.ll
echo $?  # 42
```

A package directory loads all its direct `.e` files. A single file loads only
that file plus its imports. Imports resolve relative to the importing file, then from the parent of
the package directory. Use `func main() -> Int` for the entry point. A single
file of top-level statements can also run as a script with an implicit main.
The parser, typed IR translator and LLVM backend must all support each construct.

Use `--check` for front-end diagnostics and package declaration counts without
execution. Checking is the default for both directories and individual files.
Both check modes work without LLVM.

### Ownership checks

Place the [ownership package](../packages/ownership) beside your application
directory and add `import ownership;` in each checked file. The compiler embeds
the package grammar at build time and evaluates the imported Elite rules during
translation. Run these checks from the repository root.

```sh
build/bin/elite --check packages/ownership_example
build/bin/elite --check packages/ownership_invalid/move.e  # expected conflict
```

Use `ref x` for shared access, `mut ref x` for exclusive access and
`let y := x;` to consume a binding. Borrowed parameters use the same modifiers.
The [example](../packages/ownership_example/main.e) uses a shared reference for
the last time before mutating the owner. Fields and array elements share their
root variable's state. Branches must agree at the join. Raw pointer aliases
and automatic destruction are outside this check. Release allocations explicitly.

### Mixing checked and ordinary source files

Run `build/bin/elite --check packages/ownership_interop/main.e` to check the
[three-file example](../packages/ownership_interop/main.e). An ordinary file
calls `counters.bump(count)` directly. The `mut ref Int` signature requires
writable storage. The compiler borrows it for the call and checks overlapping
arguments using the callee's rules. A shared parameter can also take a temporary.
The import does not propagate to the caller.

A checked file can pass values normally. For an ordinary pointer parameter use
`legacy.increment(mut ref count)` with `*Int`, or `legacy.load(ref count)` with
`*const Int`. This conversion requires a visible body that only dereferences
the pointer. Copying, returning, forwarding or deleting it prevents conversion.
This applies to direct calls between source files. Raw pointer arguments retain
their ordinary semantics.

### Compile-time evaluation

Use `const` for an immutable scalar binding at file or block scope. Use
`eval(expression)` to require a compile-time result inside a runtime expression.
The built-in takes one positional expression. Translation fails if the result
depends on runtime input. A user declaration named `eval` takes precedence,
just as it does for `cast`.

```elite
func square(x: Int) -> Int { return x * x; }
const width = eval(square(4));
func main() -> Int {
    const extra = 10;
    return eval(width * 2 + extra);
}
```

The front end produces a literal 42 for the return value even without LLVM.
Fixed array lengths also accept constant expressions such as `[Int; width + 1]`.
A normal `let` initialized with `eval(...)` still creates runtime storage.

The evaluator interprets typed IR for integers, floating-point numbers and
booleans. It supports numeric conversions, short-circuit logic, direct calls,
local updates, branches, loops and deferred cleanup. Runtime storage, external
calls, indirect calls and aggregate values are unavailable during evaluation.
Each source module has a budget of 100,000 evaluation steps and calls may nest
64 levels. Evaluation errors are reported by `--check`.

### LLVM library API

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
`while`, `for`, `do … while`, `do … until`, `break` and `continue`.
Both `do` loops execute the body before testing the condition, including on
the first iteration. A `continue` jumps to the condition in either form.
Postfix `++` and `--` evaluate a writable numeric place once and return its
old value. Aggregate ABI lowering, variadic calls,
exceptions and dynamic dispatch are outside this subset.

On native Linux with LLVM 23 llc and a C compiler, the CInterop test compiles
[generated IR](../test/CInterop.cpp) to an object and links and runs a
[C caller](../test/CInterop.c). Narrow integer ABI attributes have been tested
on Linux x86-64.

## Running LLVM IR with ORC JIT

Enabling LLVM also builds `EliteJIT` and `elite-jit`. Run only trusted IR.
The JIT executes native code in the current process and can resolve exported
host symbols. LLVM verification checks IR structure and provides no isolation.

```sh
printf 'define i32 @main() { ret i32 42 }\n' > example.ll
build/bin/elite-jit example.ll
echo $?  # 42
```

The optional second argument selects an exported C entry with signature
`i32 ()`. The CLI returns the entry result as its process exit status.
Loading or lookup errors print a diagnostic and exit with status 1.

Link C++ callers with `EliteJIT` and include `Elite/JIT/JIT.h`.

```cpp
Elite::JIT::Engine jit(R"(
    define i32 @inc(i32 %x) {
        %sum = add i32 %x, 1
        ret i32 %sum
    }
)");
auto answer = jit.run<std::int32_t>("inc", std::int32_t{41});
```

The engine also accepts an `Elite::IR::Module` directly via CodeGen. Reuse
the engine for multiple calls. Each engine owns its compiled code and globals.
Only use pointers to JIT storage while the engine is alive. The host entry
API checks fixed C signatures for i32, i64, float, double, native pointers
and void results. Callers must supply valid pointer arguments. See
[test/JIT.cpp](../test/JIT.cpp) for examples.

### Command golden tests

With CodeGen enabled, CTest discovers `test/golden/jit/*.golden`.
Run these with `ctest --test-dir build -R '^Golden\.jit\.' --output-on-failure`.

```text
#case run a script
<<< script
return 42;
>>> --run
exit 42
#case end
```

Use `>>> --run @script` to select a named input.
Omitting `@id` selects the most recent input. Commands can share an input
with AST, IR and error checks. Each command records the exit status, then
nonempty stdout and stderr under separate headings. Compiler options such as
`>>> --run`, `>>> --check` and `>>> --emit-llvm` default to the current input.
Use `>>> elite-jit {stdout}` to execute emitted IR. Double-quote arguments
containing spaces. No shell is involved.

- `{input}` is the input block written to a temporary .e file.
- `{root}/...` selects a file or directory relative to the repository root.
- `{stdout}` is the previous command's raw stdout file for the same input.

See [run.golden](../test/golden/jit/run.golden) for a compile-and-run sequence.
Use `build/bin/golden_test test/golden/jit/run.golden --dump` to inspect actual
results. The command still returns a failure status on a mismatch.

### Calling Elite from C and C++

Use the same entry file for both exports. The header contains the file's
public functions and external prototypes, excluding `main` and `@private`
helpers. Imported files are compiled as dependencies. The C++ declarations
use C linkage. The library API is `Elite::CodeGen::emitCHeader(module)`.

In [examples/interop.e](../examples/interop.e), the prototype
`func adjustScore(x: Int) -> Int;` declares a function supplied by the host.
The Elite function `score` calls it after doubling its input. With LLVM 23
and a C compiler on Linux, run the following from the repository root.

```sh
build/bin/elite --emit-c-header examples/interop.e > score.h
build/bin/elite --emit-llvm examples/interop.e > score.ll
llc-23 -filetype=obj -relocation-model=pic score.ll -o score.o
cat > caller.c <<'C'
#include "score.h"
#include <stdio.h>

int32_t adjustScore(int32_t x) { return x + 2; }

int main(void) {
    printf("%d\n", (int)score(20));
    return 0;
}
C
cc -std=c11 caller.c score.o -o caller
./caller  # 42
```

Elite `Int`, `Int64`, `Bool`, `Float`, `String` and `Void` map to `int32_t`,
`int64_t`, `bool`, `double`, `const char *` and `void`. Strings must be
NUL-terminated and remain valid while in use. No ownership transfer is
generated. The typed IR API also supports signed and unsigned 8/16/32/64-bit
integers, float32, pointers and references. Structure pointers use forward
declarations. The caller supplies the matching layout. Aggregate values and variadic
functions are unsupported. Use C-compatible names and a matching host ABI.

### Fixed-size multidimensional arrays

```elite
let a: [Int; 2, 3] = [[1, 2, 3], [4, 5, 6]];
a[1, 2] = 42;
return a[5];
```

Dimensions are non-negative integer literals in outermost-to-innermost order.
The array stores six consecutive integers in row-major order. Each coordinate
is zero-based. Use either all coordinates or one linear index. For example,
`a[1, 2]` and `a[5]` refer to the same element. The compiler rejects
`a[0, 3]` even though the corresponding linear offset would fit. Dynamic
out-of-range indices trap at runtime.

Use nested lists matching the declared shape. Shape is part of the type,
so `[Int; 2, 3]`, `[Int; 3, 2]` and `[Int; 6]` are distinct. The existing
nested array type `[[Int; 3]; 2]` still supports selecting a row with
`a[1]` and an element with `a[1][2]`. Unannotated nested literals retain
that nested array type.
