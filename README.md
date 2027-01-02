<p align="center">
  <img src="doc/misc/elite.png" width="360" alt="Elite">
</p>
<p align="center">
  <img alt="Experimental" src="https://img.shields.io/badge/status-experimental-d97706">
  <img alt="C++20" src="https://img.shields.io/badge/C%2B%2B-20-00599C">
  <img alt="LLVM 23.1" src="https://img.shields.io/badge/LLVM-23.1-475569">
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-16835b"></a>
</p>

<p align="center"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>


Elite is an experimental programming language that explores how much of a language you can build with ordinary functions and libraries.

## Why build Elite?

Imagine adding `defer` to a language so that a file closes when you leave its scope. Writing a function to close the file is easy. The tricky part is knowing which paths leave the scope. What happens on an early `return`? What if a `break` exits a loop but leaves the file in scope? If several resources need cleanup, which one goes first?

The compiler already tracks scopes, types, and control flow. **What could library authors build if they had access to that information?** Elite explores how a library could define features like `defer` and give the compiler enough information to check their use.

## What makes Elite different?

- **Functions can work with code.** The design extends familiar operations on values to types and syntax. The examples below show three ways to express the same idea, squaring a number.
- **The same operation can run at different stages.** A compiler can determine field offsets when it knows a record's schema. If the schema arrives in a spreadsheet at runtime, we'd like to reuse the same record builder then.
- **Language features could ship in packages.** A package could supply runtime functions alongside syntax and compile-time transformations. The library would define the feature's behavior, and the compiler would check the generated code.

Today, Elite supports functions, macros, structs, arrays, and enums. You can run programs with the LLVM JIT and generate C headers. The compiler extension API and runtime type construction are still experimental.

On Linux with LLVM 23 and `llc`, [build a native executable](doc/compiler-guide.md#build-a-native-executable) with `build/bin/elite --build examples/basics/sum.e -o sum`, then run `./sum`.

Use `-O0` through `-O3` with `--build`, `--emit-llvm` or `--run`, for example `build/bin/elite -O2 --run examples/basics/sum.e`. `-O` means `-O1`. Omitting the flag preserves the original LLVM defaults.

## Examples you can run

Browse the [example index](examples/README.md) and [library index](library/README.md).

After [building with LLVM](#enable-llvm-and-the-jit), save any one of these programs as `demo.e`. Run `build/bin/elite --run demo.e`, then immediately run `echo $?` in Bash. Elite uses the return value of `main` as the process exit status.

### Square a number

```elite
func square(x: Int) -> Int {
    return x * x;
}

func main() -> Int {
    return square(6);
}
```

This returns `36`. Elite's `Int` is a signed 32-bit integer.

Use `return eval(square(6));` to require [compile-time evaluation](doc/compiler-guide.md#compile-time-evaluation). You can also bind the result with `const n = square(6);`.

### Generate a function call with a macro

```elite
func twice(x: Int) -> Int { return x + x; }

macro doubleIt(x) { return twice(x); }

func main() -> Int {
    return @doubleIt(21);
}
```

The macro expands `@doubleIt(21)` to `twice(21)`, so the program returns `42`. To see a macro used across packages, follow the [example entry point](test/fixtures/packages/app/main.e) to the [macro definition](test/fixtures/packages/tools/macros.e).

### Match an enum

```elite
enum Signal { Stop, Go, }

func speed(signal: Signal) -> Int {
    return match signal {
        Signal.Stop => 0,
        Signal.Go => 60,
    };
}

func main() -> Int {
    return speed(Signal.Go);
}
```

This returns `60`. Try adding `Wait` to `Signal`, then run `build/bin/elite --check demo.e`. The compiler identifies the missing case with `Non-exhaustive match, missing Wait`.

### Standard library

Run `build/bin/elite --run examples/stdlib/stdlib.e` to print `sum = 42`. Use `import std;` or [import individual modules](doc/compiler-guide.md#standard-library) for math, strings, containers, I/O and the filesystem. [Scan a source directory](examples/stdlib/sources.e) with read-only slices and a byte vector.

### Load the OO library

Run `build/bin/elite --run examples/oo/interfaces.e` to try [interfaces and single inheritance](doc/compiler-guide.md#interfaces-and-single-inheritance). The example exits with 42 and needs no native OO library.

On native Linux with LLVM 23 and `llc`, the [object example](examples/oo/objects.e) runs with `build/bin/elite --run --load build/lib/libelite_oo.so examples/oo/objects.e` and returns 42. The library registers [lifetime hooks](doc/compiler-guide.md#register-lifetime-hooks) so objects are released automatically at scope exit. See the [build and lifetime notes](doc/compiler-guide.md#load-an-object-library).

## Design sketches

These examples are pseudocode from the [design notes on staged computation](doc/design/stages.md). The current compiler cannot run them directly.

### Pass a type, get a function

Suppose multiplying two values of type `T` produces another `T`.

```elite
func squareFor(T: Type) -> Fn(T) -> T {
    return (x: T) => x * x
}

let squareInt = squareFor(int32)
let result = squareInt(6)
```

The first call chooses the type. The second supplies the value. You can reuse `squareInt` for as many integers as you like.

### Pass syntax, get syntax

Suppose the expression to square is `next()`. Generating `next() * next()` would consume two values. The generator can instead introduce a local variable.

```elite
func squareExpr(e: Syntax) -> Syntax {
    return quote {
        let t = $(e)
        t * t
    }
}
```

During expansion, `$(e)` inserts the expression into the quoted code. When that code runs, it calls `next()` just once. The library author controls how often the generated program evaluates its input.

## Developer guide

The design documents are in Chinese. The compiler and JIT guide is in English.

| Topic | Start here |
| --- | --- |
| Goals, trade-offs, and open questions | [Language design](doc/Elite-design.md), especially chapters 2 and 14 |
| Compile-time and runtime behavior | [Stages](doc/design/stages.md) · [Runtime types and specialization](doc/design/runtime.md) |
| Building language features as libraries | [The compiler core and defer](doc/design/core.md) · [Compiler extensions](doc/design/features.md) · [All design topics](doc/design/README.md) |
| Current language support | [CLI regression cases](test/golden/) · [JIT tests](test/JIT.cpp) |
| Embedding the JIT, calling C, and adding tests | [Compiler and JIT guide](doc/compiler-guide.md) |

To trace a program through the compiler, start at the [CLI](src/main.cpp) and follow the [parser](src/Parser/), [semantic translation](src/Translater/IRTranslate.cpp), [LLVM code generation](src/CodeGen/CodeGen.cpp), and [JIT execution](src/JIT/JIT.cpp).

## Build and test

You'll need CMake 3.20 or newer, a C++20 compiler, and Git. Tests are enabled by default. CMake fetches a pinned revision of ZeroErr on the first configure. To skip the tests and the download, add `-DBUILD_TESTING=OFF` when configuring.

### Build the front end

Run these commands from the repository root to check source files and packages without LLVM.

```sh
cmake -S . -B build-front -DCMAKE_BUILD_TYPE=Release
cmake --build build-front --config Release
ctest --test-dir build-front -C Release --output-on-failure
build-front/bin/elite --check examples/basics/sum.e
```

### Enable LLVM and the JIT

Install the LLVM 23.1 development files and a C compiler. These commands assume Linux and a single-configuration generator. If your distribution uses versioned executable names, replace `llvm-config` with `llvm-config-23`.

```sh
mkdir -p build
printf 'enable_language(C)\n' > build/enable-c.cmake
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
  -DELITE_BUILD_CODEGEN=ON \
  -DLLVM_DIR="$(llvm-config --cmakedir)" \
  -DCMAKE_PROJECT_Elite_INCLUDE="$PWD/build/enable-c.cmake"
cmake --build build --config Release
ctest --test-dir build -C Release --output-on-failure
build/bin/elite --run examples/basics/sum.e
echo $?  # 42
```

The CMake helper enables C for LLVM's FFI configuration check. The JIT executes code in the current process, so only run source you trust. With a multi-configuration generator such as Visual Studio, look for the executables under `bin/Release/`.

## Scoped code and syntax imports

Ordinary top-level imports remain file-wide. Inside a function or block,
`import helpers;` exposes direct exports from that statement to the closing
brace. Nested blocks inherit the imports. When two imports expose the same
name, qualify the call, for example `helpers.twice(3)`. Dependencies of a
code module are not implicitly re-exported.

A top-level `syntax` declaration may appear between ordinary declarations.
Its rules are available after the closing brace in the same file. An
`import Power;` makes the module's code and syntax available together.
Imported syntax starts after the semicolon and ends at the enclosing brace.
The compiler ignores strings and line comments when finding declarations
and preserves source positions for diagnostics.

For a larger package, put the rules in `math/notation.e` and the functions
in `math/functions.e`. Clients use `import math;` in either layout.
See [the split records package](examples/syntax/records) and
[the mixed object module](library/oo/views.e).

The [base grammar](src/Parser/Elite.e) follows the same declaration
format. See the [bootstrap guide](doc/design/bootstrap.md#如何修改定义语法的语言)
for the reader upgrade sequence. Use `elite --check Power.e` to check a
definition independently.

For a runnable example, put these two files in the same directory.

**Power.e**

```elite
struct Number { let value: Int; }

syntax Power {
    use Elite
    bind ir Pow binary **
    rules
        Expr.Pow = Expr "**" Expr {group Power, right}
}

func base() -> Int { return Number(2).value; }
```

**main.e**

```elite
func main() -> Int {
    let result = 0;
    {
        import Power;
        result = base() ** 3 ** 2;
    }
    return result / 16;
}
```

Run `elite --run main.e` to get exit status 32. Integer exponentiation
evaluates each operand once, returns one for exponent zero and traps for
negative exponents. Arithmetic follows the existing integer overflow rules.

Syntax modules are resolved beside the importing file, then under the
common import root. Dots in a module path become directory separators.
The module declaration must match the requested name. Use a unique
constructor name for each added expression in the composed grammar.

The `bind ir Constructor kind target` directive binds an expression to an
existing typed translation rule. Use `binary +` or `unary -` for operators,
or `call twice` to pass the expression operands to an Elite function in
lexical scope. Import the function separately if needed. See
[MathSyntax.e](test/fixtures/scoped/MathSyntax.e) and
[main.e](test/fixtures/scoped/main.e) for the combined example.

Scoped extensions can use existing priority groups. Global priorities,
restrictions and reject rules in syntax extensions are rejected
because they could change parsing outside the importing block.

## Function and operator overloads

Ordinary functions and operators select a signature at compile time.

```elite
struct Box { let x: Int; }
func read(a: Int) -> Int { return a; }
func read(a: Box) -> Int { return a.x; }
operator +(a: Box, b: Int) -> Box { return Box(a.x + b); }
operator -(a: Box) -> Box { return Box(-a.x); }
func main() -> Int { return read(-Box(2) + 44); }
```

The parameter types identify each overload. A different return type or
parameter name alone cannot distinguish two declarations. Among viable
candidates, local definitions take precedence over direct imports, then
default numeric literal types and fewer omitted arguments win. Equal ranks
are ambiguous. Use a qualified call such as `vector.operator <*>(a, b)`
to select a module. Typed arguments require an exact match. Bind an array
literal or lambda to a typed local to disambiguate contextual arguments.

Use one or two required parameters for operators. Comparisons return
`Bool`. Overloading a built-in arithmetic, comparison or bitwise operator
requires a struct or enum operand. Assignment and short-circuit operators
are reserved. Entry points, external declarations and compile-time
generators have a single signature.

To add a new symbol, define its grammar and bind the spelling in an Elite syntax module.

```elite
syntax Operators {
    use Elite
    bind ir Dot binary <*>
    rules
        Expr.Dot = Expr "<*>" Expr {group Product, left}
}
```

Declare `operator <*>(a: Vec, b: Vec) -> Int` in the implementation
module. Import the grammar with `import Operators;` and the implementation
with `import vector;`. The [working example](test/fixtures/overloads/main.e)
also uses a custom prefix operator. Run it with
`elite --run test/fixtures/overloads/main.e` for exit status 42.

Overloads lower to direct calls. The C header uses distinct link names for
overloads and preserves the names of ordinary single-signature functions.

## License

Elite is distributed under the [MIT License](LICENSE). Copyright © 2018 Xiaofan Sun.
