# Elite compiler and JIT guide

[Back to Elite](../README.md)

Run commands from the repository root after [building Elite](../README.md#build-and-test). The examples assume an LLVM-enabled build in `build`.

## Source diagnostics

Elite prints source excerpts when stderr is a terminal. Redirected output
keeps the compact format. Put the format option before the command to
override this choice.

```sh
build/bin/elite --diagnostics=pretty --check test/fixtures/diagnostics/main.e
build/bin/elite --diagnostics=plain --check test/fixtures/diagnostics/main.e
```

Pretty diagnostics show expected and actual types for mismatched arguments,
initializers, assignments and return expressions. Failed overload resolution
shows the argument types and up to three candidate signatures with their
declared constraints. For a single candidate with one inferred type for a
parameter, Elite also reports the failed constraint, for example
`Bool does not satisfy Integer`. A `?` marks an argument that still needs context.
Uninitialized reads and missing returns point into the module being checked,
including imported code.

The first command reports the error in the imported file. With the absolute
path shortened, its output is

```text
broken.e:2:12: error: Unbound variable: missing
2 |     return missing;
  |            ^~~~~~~
```

Lines and byte columns start at one. Parser byte offsets start at zero.
The underline stops at the end of the first affected line. A duplicate
parameter or a conflicting borrow can also show a second source location.
When source text is unavailable, Elite omits the excerpt. See the
[diagnostic tests](../test/golden/jit/diagnostics.golden).

### Trace generated syntax

Run `elite --diagnostics=pretty --check test/fixtures/diagnostics/trace/caller.e`.
The example intentionally fails. The unresolved name belongs to the quote in
`rules.e`. The caller saved the result and inserted it later. With the paths
shortened, the diagnostic reads

```text
rules.e:1:39: error: Unbound variable: missing
1 | func bad() -> Syntax { return quote { missing + 1 }; }
  |                                       ^~~~~~~
rules.e:2:33: note: expanded bad (defined at 1:6)
caller.e:3:21: note: expanded outer (defined at rules.e:2:6)
caller.e:4:12: note: inserted here
```

When the error comes from a quoted argument, the primary location stays
with the argument. Generated declarations use the expansion request as
their primary location. The trace shows up to five steps, counting the
insertion site, and reports the number omitted. Use `--diagnostics=plain`
to print only the primary location and message. These records live only
during translation. They are not serialized into ELP or runtime code.

## Publish an Elite library

```sh
build/bin/elite --lib examples/generics/operations.e -o operations.elp
build/bin/elite --inspect operations.elp
mkdir -p consumer
cp examples/generics/main.e consumer/
build/bin/elite --check consumer/main.e
build/bin/elite --run consumer/main.e
echo $?  # 42
```

Only the last run needs LLVM. Use `--lib library/ownership` to publish a
directory. The default output is the input stem plus `.elp` in the working
directory. Packages publish code and top-level `syntax` declarations from their direct `.e` files.
Publish dependencies separately, keeping the import hierarchy. Each search
location prefers a .e file, then a source directory, then an .elp archive.
A top-level import enables the package's grammar for that file.

The [ELP v2 format](../src/ELP/README.md) stores resolved functions and types
in `ir/` records. A mixed module can also contain `ast/` for macros, generators
and other declarations that require source semantics. The loader still accepts
v1 syntax packages. Publication uses the expanded declarations. This lets a
consumer load a generated record from IR without replaying its generator,
even when a macro from the same file remains in the syntax section.
Inspecting records does not evaluate library code.
Compile only trusted packages.

## Build a native executable

On native Linux, configure with `ELITE_BUILD_CODEGEN=ON` and the matching LLVM 23
`llc` in the LLVM tools directory. Build the `elite_cli` target. The driver uses
the configured C++ compiler to link the generated object with Elite's static runtime.

```sh
build/bin/elite --build examples/generics/main.e -o demo
./demo
echo $?  # 42
build/bin/elite --build test/fixtures/packages/app
./a.out
echo $?  # 12
```

Use a file or package directory with one `func main() -> Int`. The output defaults
to `a.out` in the current directory. The executable needs compatible system libraries
but runs without Elite or LLVM. The driver uses build-time paths for the tools and
runtime archive. Keep them available when compiling. JIT library loading via
`--load` is only available with `--run`.

`--build` reuses a cache of LLVM IR and object files when the compiler, entry,
optimization level and imported sources are unchanged. The default cache directory
is `.elite-cache` under the project root. Pass `--cache` to choose another
directory, or `--rebuild` to ignore existing entries. `-O0` through `-O3` select
the LLVM optimization level for `--build`, `--watch` and `--serve`; `-O` means
`-O1`. Omitting the flag preserves the original LLVM defaults.

```sh
build/bin/elite --serve --cache /tmp/elite-cache .
```

The service reads one command per line: `check <input>`, `build <input> [-o output]`,
`status`, `invalidate` and `quit`. Input paths may contain spaces. A successful command prints `ok`. An unchanged
check or build prints `ok cached`. Failures print diagnostics on stderr and
`error` on stdout, then the service keeps running.

```sh
build/bin/elite --watch examples/generics/main.e -o demo
```

`--watch` rebuilds the executable when the import graph fingerprint changes.

`--serve` handles one command at a time. Concurrent `--build`, `--serve` and
`--watch` processes may share a cache directory; each entry cache is locked
while it is read or published. If sources change during compilation, that
result is not stored.

## Run Elite source

After building with LLVM enabled, run trusted source in the current process.
The process exit status is the program's Int return value.

```sh
build/bin/elite --run examples/basics/sum.e
echo $?  # 42
build/bin/elite --run test/fixtures/packages/app
echo $?  # 12
build/bin/elite --emit-llvm examples/basics/sum.e > sum.ll
build/bin/elite-jit sum.ll
echo $?  # 42
```

A package directory loads all its direct `.e` files. A directory with only
nested folders is a namespace and does not match. A single file loads only
that file plus its imports. Imports search the importing file’s directory and the entry package’s parent.
The nearest ancestor directory containing a regular `.elite-root` file marks the
project boundary. In a marked project the compiler also searches the project
root and then its `library/` directory. The marker may be empty. If the entry
directory is the root, lookup stays inside it. Without a marker the package
parent remains the boundary. Module IDs are relative to this boundary.

For example, [basic ownership](../examples/ownership/basic/main.e) imports
`ownership` from [library/ownership](../library/ownership). Explicit
`library.oo` imports and syntax modules such as `library.oo` resolve from the
root. Syntax dependencies also search the importing grammar’s parent.
Local `std` packages still override embedded modules. The compiler skips
the extra `library/` search for `std` and `std.*` so that the standard
library source tree does not shadow embedded modules.

Use `func main() -> Int` for the entry point. A single
file of top-level statements can also run as a script with an implicit main.
The parser, typed IR translator and LLVM backend must all support each construct.

Use `--check` for front-end diagnostics and package declaration counts without
execution. Checking is the default for both directories and individual files.
Both check modes work without LLVM.

### Standard library

The compiler embeds the [Elite sources](../library/std) at build time. Local imports take precedence. Import all modules with `import std;` or select modules individually. Run `build/bin/elite --run examples/stdlib/stdlib.e` for a [complete example](../examples/stdlib/stdlib.e).

| Module | Operations |
| --- | --- |
| `std.math` | Integer and Float min, max, clamp and absolute value, integer GCD, Float parse, finite checks and round-trip formatting |
| `std.strings` | Borrowed Slice(UInt8), reusable std.Vector(UInt8), ASCII classification, search, split, join, replace, escape, format, and integer conversion |
| `std.utf8` | UTF-8 validity, code-point count, and decoding from a byte offset |
| `std.bytes` | Shared `Bytes` buffers that store NUL and 255, with indexed access, append, copy, clone, String conversion and hex encode/decode |
| `std.vector` | Growable IntVector with indexed updates, insertion, removal and sorting |
| `std.map` | StringMap with String keys and Int values, linear lookup |
| `std.fs` | Path operations, canonical root checks, file metadata, modification time, sorted one-level and recursive directory snapshots, file operations, recursive delete, current directory and temporary directories |
| `std.io` | Console output, stderr, whole files, lines, text chunks, raw bytes, seek/tell and host error codes |
| `std.records` | Generic ValueResult and ValuePair records with constructor inference |
| `std.bitset` | Fixed-width bit sets with membership, population count, union and intersection |
| `std.hash` | Hash and equality functions for Int, Bool and String keys |
| `std.memory` | ArenaId and generation checks for typed arenas |
| `std.errors` | Error codes and messages with immutable context via `withContext` |
| `std.process` | User arguments, environment lookup, argv-style spawn with cwd, environment and stdin overrides, and captured stdout/stderr |
| `std.time` | Unix timestamps in seconds and milliseconds, plus a monotonic millisecond clock |
| `std.thread` | Thread jobs used by `library.thread`, plus `sleep` |
| `std.sync` | Mutex protecting one Int, non-copyable Guard, tryLock, and condition variables |
| `std.atomic` | Sequentially consistent AtomicInt load, store, and fetchAdd |
| `std.channel` | Bounded Int channels with send, recv, and close |

Run `build/bin/elite --run examples/stdlib/sources.e -- library/std/modules` to forward arguments after the separator. Native executables built with `--build` accept arguments directly through the Linux linker wrapper for main. Both omit the executable name. Check `.ok` to distinguish an empty argument from an invalid index. Standalone JIT hosts default to zero arguments.

Use `eprint` or `eprintln` for flushed diagnostics. A positive `file.readChunk(limit)` byte limit can split UTF-8 characters. A final short chunk succeeds before the next call reports EOF. Embedded NUL is an error and may consume input. For bounded-memory streaming, reuse a heap array of type `[UInt8;]` with `file.readInto(buffer)`. It accepts binary data including NUL and returns the number of bytes read, 0 at EOF, or -1 on error (including an empty buffer). Only the returned prefix is valid for this read. Release the array with `delete[] buffer;` after the loop.

Copies of a container or file share its state. The last owner releases it automatically. Check `.ok` before reading `.value` or `.text`. For line input, `.eof` distinguishes end of input from an error. Use byte operations for embedded NULs. String occupies 16 bytes on little-endian 64-bit targets. Up to 14 bytes fit inline alongside the tag and terminator. Long dynamic strings share an atomically counted allocation. Views borrow their source through the last use of any subview. A computed source gets a hidden temporary. Rebuild native modules and the runtime together. Link native objects with a C++ linker and `build/lib/libruntime.a`. See the [API reference in Chinese](standard-library.md).

Run [examples/stdlib/sources.e](../examples/stdlib/sources.e) from the checkout root to scan the standard library. Use `let bytes = view(text);` for a read-only slice of immutable String storage. Pass it to a function with a `Slice(UInt8)` parameter or borrow a subrange with `bytes[i:j]`. Slice bounds are checked. Build text with `let out = std.Vector(UInt8)();`, `out.append(bytes);` and `out.appendInt(42);`. Assignment copies the bytes. Parameters borrow the vector. `out.toString()` copies an immutable snapshot, returning an empty string if the vector contains NUL. Filesystem results expose `ok` and a host error `code`. `resolveWithin` compares canonical path components but cannot prevent a later symlink swap.

### Expression blocks and updates

A block evaluates its final expression before running deferred actions in
reverse order. A trailing semicolon discards the value and gives the block
type `Void`. A value-producing `if` requires a Boolean condition, an `else`
and two blocks with matching result types. Only the selected block runs.
A `match` arm may also contain a block expression.

```elite
let x = if (ready) { let n = read(); n + 1 } else { 0 };
let twice: Fn(Int, Int) = (n: Int) => { let v = n * 2; v };
```

A block lambda also accepts a final explicit `return`. Use tail expressions
for nested value blocks. A block cannot yield the address of its own local
directly. See the [runnable example](../examples/basics/expressions.e).

Prefix `++x` and `--x` yield the new value. Postfix `x++` and `x--` yield
the old value. Separate two unary signs with whitespace to apply them
individually. Assignment associates to the right. For ordinary scalar
variables, `x = y = 42` stores 42 in both, and `x += 1` yields 43.
Replacements with lifecycle hooks still transfer ownership to the
destination and produce `Void`. An assignment can still be deferred.

### Generic functions and constant parameters

A single direct type parameter can use a shared runtime body. Both
`id(42)` and `id(Int, 42)` pass a descriptor. Plain descriptors contain a 64-bit size. Managed types set its top bit and append retain and release callbacks for erased storage. Rebuild generic providers and consumers together. Use `id(Int)` to bind the
type and obtain a function value. These forms work without importing
`inference`. Import that package for numeric conversions and custom policies.

Use `@comptime T: Type` when the body needs a concrete type. Constrained
functions also specialize. Older code that relied on an inference import to
compile an unconstrained expression such as `x + x` should use one of these
forms. Explicit static type arguments require an unambiguous function name.

```elite
struct Buffer(T: Type, N: Int) { let data: [T; N]; }
let Four = Buffer(Int, 2 + 2);
func id(T: Type, x: T) -> T { return x; }
func twice(@comptime T: Type, x: T) -> T { return x + x; }
func read(b: Buffer(Int, 4)) -> Int { return b.data[3]; }
func main() -> Int { return id(twice(read(Four([0, 0, 0, 21])))); }
```

Supply constant parameters explicitly. Record declarations accept Int, Bool
and String values in addition to Type. Use a decimal Int literal in a type
annotation, or bind the result of a type factory to a name first. An ELP
unit that materializes factory-local records retains its syntax so consumers
can rebuild the same type identities as the exported signatures.

### Generic records and compound assignment

Declare type parameters on a struct. Use a type application in annotations
and construct with either `Box(Int)(42)` or `Box(42)`. A named specialization is a
distinct nominal record. Import its defining module to reuse it across files.

```elite
struct Box(T: Type) { let value: T; }
struct Node(T: Type) { let value: T; let next: *Node(T); }
specialize IntNode = Node(Int);
func main() -> Int {
    let tail = IntNode(2, null);
    let head = IntNode(40, &tail);
    let b: Box(Int) = Box(head.value);
    b.value += head.next.value;
    return b.value;
}
```

Import a template with `import boxes;` and use `boxes.Box(Int)` or
`boxes.Box(42)`. The same template and resolved type arguments share an
instance across files. Inference matches direct parameters and nested generic records recursively.
For a field of type `Box(Box(T))`, a `Box(Box(Int))` argument binds T to Int.
Repeated bindings must agree. A named specialization has its own identity
and cannot replace an anonymous record application. Supply explicit type
arguments when the relevant fields are omitted or only supply null pointers. Recursive links require indirection. See the [record tests](../test/golden/jit/records.golden).

The arithmetic assignments `+=`, `-=`, `*=`, `/=`, `%=` and integer updates
`&=`, `|=`, `^=`, `<<=`, `>>=` evaluate the destination once before the right operand. The corresponding binary operation must produce the target type.
Pointer updates support addition and subtraction of integer offsets.

Import `std.records` to infer a pair with `let pair = ValuePair("name", 42);`.
Use the named constructor for a named specialization. ParsedInt, MapResult
and VectorResult specialize the same ValueResult record and remain distinct
overload targets. Deque uses boxed elements. Vector stores its live elements contiguously.

### Named standard library specializations

Declare `specialize Tokens = std.Vector(Token);` at file scope and call `makeTokens()` to construct a vector. The source compiler expands declarations from [Elite templates](../library/std/templates). Each declaration creates a distinct nominal type. Import its defining file to share that type. Ordered maps and sets require a strict weak ordering via `<` and iterate by sorted index. Vector assignment copies contiguous storage using each element’s copy protocol. SharedVector, ordered Map and Set retain shared handles on assignment. Ordinary arguments borrow the container. With `import ownership;`, `let dst := src;` transfers the allocation without copying elements. Growth invalidates element addresses. Use `cloneWith(fn)` for custom copying of vector elements or map values. See [the parser snapshot example](../examples/stdlib/snapshots.e) and [the API reference](standard-library.md).

#### Declaration templates and nested containers

A record with only fields can use a generic struct. A `template` groups
a record with its functions, hooks and dependent specializations. The
[stack example](../examples/stdlib/templates.e) uses the same expansion
mechanism as the standard collections.

```elite
template Cell(T: Type) {
    struct Self { let value: T; }
    func makeSelf(value: T) -> Self { return Self(value); }
}
specialize Cells = std.Vector(Cell(Int));
func main() -> Int {
    let cells = makeCells();
    cells.push(Cell(Int)(42));
    let cell = cells.getOr(0, Cell(Int)(0));
    return cell.value;
}
```

Template parameters denote types. `Self` names the generated type and
a trailing `Self` in a factory name is replaced with the specialization name.
Use `__Storage` for instance-local declarations and `make__Storage()` to
call their generated factory. The prefix `shared__` is reserved for internal
overloads. Anonymous construction calls `makeSelf` if present and otherwise
uses the record constructor. Anonymous standard containers can share instances across modules
when their type arguments and dependencies resolve consistently. Hash
containers require the built-in hash policy and supported keys. Arena requires
the built-in memory provider. Import a named specialization to share containers
with custom policies or other file-local dependencies. A direct file-level import exposes declaration templates from source or ELP.
For example, [stack.e](../examples/stdlib/stack.e) exports `Stack`.
After `import stack;`, use `specialize Numbers = stack.Stack(Int);` or
`let values = stack.Stack(Int)();`. Both qualified and unqualified calls to
the same template share an anonymous instance in one consumer. Local templates
take precedence. Qualify ambiguous imports. A reference to a sibling template
inside a template body first searches the defining package. Ordinary generated
code is checked in the consumer. Put required imports in the template body or
make them visible in the consumer. Cyclic declaration expansion is rejected.

#### Work queues and algorithms

The [worklist example](../examples/stdlib/worklist.e) combines `bitSet(256)`
from `std.bitset` with `specialize Pending = std.Deque(Int);`. Bit set size
is the width. Count reports the number of members. Deque uses a ring buffer.
Read with `frontOr` or `backOr` before popping. Pop returns a success flag.

Named Vector specializations provide `pop`, `frontOr`, `backOr`, `reverse`,
`findIf`, `countIf`, `eraseIf`, `any`, `all`, `filter`, `sortBy`, `lowerBound` and `upperBound`.
`specialize Ready = std.PriorityQueue(Int);` keeps the smallest value at the front.
`pop` returns a success flag. `eraseIf` removes matching elements and returns
the removed count. The in-place heap sort is unstable. Use the same
strict weak ordering for sorting and binary searches. Callbacks must leave
the vector unchanged. See the [algorithm tests](../test/fixtures/stdlib/algorithms.e).

#### Hash collections

Import `std.hash` and declare `specialize Counts = std.HashMap(String, Int);`
or `specialize Names = std.HashSet(String);`. See the [counting example](../examples/stdlib/hash.e).
For custom keys overload `hashKey(K) -> Int` and `keysEqual(K, K) -> Bool`.
Equal keys must hash identically. Keep keys stable while stored. `keyOr` and
`valueOr` read a slot by index. Erasure shifts later slots down, so indexes
before the removed entry stay valid and later indexes decrease by one. Use
ordered Map and Set for sorted output.
A map clone shares nested handles unless you provide a copier to `cloneWith`.

#### Typed arenas

Import `std.memory` and declare `specialize Nodes = std.Arena(Node);`.
Use `let nodes = makeNodes();` and `let id = nodes.create(value);`.
Reads through `nodes.getOr(id, fallback)` copy a value. Updates through
`nodes.set(id, value)` reject invalid IDs. Copies share pages of 256 elements.
A reset invalidates all IDs for every alias. The last owner frees all pages.
IDs are checked at runtime and are local to one runtime instance. Elements
with lifecycle handlers are unsupported. See the [tree example](../examples/stdlib/arena.e).

#### Propagating Result errors

Use `import library.result;` to enable
`let text = readSource(path)?;` in a function block. The operation runs once.
On success the local receives the payload. Failure returns through the normal
cleanup path. For a function returning a named Result specialization R, the
expansion calls `errR` with the error. Overload that constructor to adapt error
types as in [the example](../examples/stdlib/results.e). Without an adapter the
error types must match. The suffix applies only to a complete local initializer.
Use `isError()` to inspect a result explicitly.

### Interfaces and single inheritance

Run `build/bin/elite --run examples/oo/interfaces.e` from the repository root.
The [complete example](../examples/oo/interfaces.e) exits with 42. Import the
[grammar](../library/oo/views.e) and the
[Elite ownership helpers](../library/oo/views.e) together before the declarations.

```elite
import library.oo.views;

interface Readable { func value() -> Int; }
interface Adjustable { func add(n: Int) -> Void; }

class Base {
    let count: Int;
    func value() -> Int { return self.count; }
    func twice() -> Int { return self.value() * 2; }
}

class Counter extends Base implements Readable, Adjustable {
    let offset: Int;
    @override func value() -> Int { return super.value() + self.offset; }
    func add(n: Int) -> Void { self.count = self.count + n; }
}

func main() -> Int {
    let x = Counter(15, 4);
    let writer: Adjustable = x;
    let reader: Readable = x;
    let base: Base = x;
    writer.add(2);
    if (reader.value() != 21) { return 1; }
    return base.twice();
}
```

The generated constructor takes inherited fields first, followed by local
fields in source order. Use `Counter(...)` directly. Methods access state
through `self`. Every view of an instance shares the same state. In this example
the write changes the count to 17. The inherited `twice` calls the override,
which calls the parent implementation and adds 4.

- An interface lists bodyless methods. Each implementation must match method
  names, ordered parameter types and result types. Parameter names may differ.
  Identical requirements can share one implementation. Methods use positional
  arguments. Overloads and default method arguments are unsupported.
- A class may extend one class and implement multiple interfaces. It inherits
  its parent's contracts. Replacing a method requires `@override`. A missing
  target, a signature change, a duplicate member or a cycle fails compilation.
- Upcasts to declared interfaces and ancestors are implicit at typed bindings,
  assignments, arguments and returns. Matching method names alone grant no
  conversion. There are no downcasts or multiple base classes.
- Declare a hierarchy and its contracts together in one source file, in any
  order. Other files can import and use those types, constructors and methods.
  This version cannot extend or implement a declaration from another file.

The [Elite rules](../library/oo/src/rules.e) check the inheritance graph,
order base classes before derived classes and validate overrides and interface
implementations. Signature comparisons use the syntax of each type, including
nested function and pointer types. The same rules check member collisions,
assemble inherited fields, bind method closures and generate the constructor,
destructor and view projections. The same Elite module
collects declarations and rejects uses of a bare borrowed receiver. A class
with no subclass stores a shared owner and the instance pointer; calls on that
exact type go directly to the generated implementation. Interface values and
base-class variables that may refer to a subclass keep one bound closure per
method. The Elite lifetime hooks retain the owner on copy and destroy the
concrete state on the final release. Keep views on one thread and avoid ownership cycles.
The generated code uses the regular Elite runtime and needs no `--load`.
The separate handle-based example below demonstrates loading native code.

### Load an object library

With a native Linux build, LLVM 23 and its matching `llc`, run the following commands.

```sh
cmake --build build --target elite_oo
build/bin/elite --run --load build/lib/libelite_oo.so examples/oo/objects.e
echo $?  # 42
```

The [client](../examples/oo/objects.e) imports [library.oo](../library/oo/api.e)
for the interface and supplies a shared library at launch. The JIT resolves
external symbols from that file. Use trusted libraries only. Loading executes
native code in the current process. The library stays loaded until process exit.
The client needs the public interface and the binary with matching signatures.
The loader does not check the ABI of native functions.

[Elite methods](../library/oo/src/objects.e) implement two constructors,
dispatch and the shared `twice` algorithm. The client adds a third implementation
with `makeObject(state, config, update, inspect)`. Both callbacks take two
`Int` values. The first returns the next state and the second returns the
observed value. Two updates yield 2 for the counter, 8 for the step counter,
and 32 for the client's doubling view of a state that grew from 1 to 16.

For a local variable or parameter, `a.advance()` calls the visible function
`advance(a)`. Explicit package qualifiers keep their existing meaning. This
syntax also works with ordinary functions outside the OO package.

The [Elite implementation](../library/oo/src/objects.e) stores state, configuration,
owner counts and method table pointers in a per-thread `std.HashMap`.
The [native runtime](../runtime/src/thread.cpp) supplies thread-local storage
and atomic IDs. Only native modules that outlive thread cleanup may register
these callbacks.
The table keeps captured callback environments alive until drop. Copies share the same slot.
Scope exit releases each owner automatically. Keep objects on the creating
thread and release them before destroying the JIT engine. Invalid handles report
`alive() == false`, return zero from `value()`, and ignore updates and drops.
Handles are read-only integers in the wrapper and can be forged. Use them
only within a trusted program. This binary exposes a fixed counter interface.
Hot unloading is unsupported.

### Define function annotations

Place annotations before `func`, including visibility on external prototypes.
Move any trailing annotations to the front. A declaration gives a file-local
name to an event and an Elite handler. Definitions may follow their uses.

```elite
annotation @trace = onEnter(beginTrace);
annotation @finish = onExit(endTrace);

func putchar(code: Int) -> Int;
@private func beginTrace() -> Void { putchar(65); }
@private func endTrace() -> Void { putchar(66); }

@trace @finish
func answer() -> Int { return 42; }
```

Calling `answer()` prints `AB` and returns 42. The compiler inserts calls to
local zero-argument `Void` functions. Entry calls run in written order.
Exit calls behave like defers registered before the body. They run in reverse
order after body cleanups on return or fallthrough. No handler runs on an
abrupt process exit. Handlers cannot themselves carry function event annotations.

Function annotations require a body and preserve default public visibility.
Use `@private` to hide a handler or target. Lifecycle handlers are private.
Each annotation can appear once per function. Visibility, function events
and lifecycle rules share one annotation namespace per file. Imports never
bring annotation names into scope. Macro calls still use `@name(...)`.
This version supports function hooks without arguments or AST rewriting.

### Register lifetime hooks

Declare an annotation in the source file that defines the record. The handler
takes one borrowed record by value and normally returns `Void`. An exclusive
copy handler can return the record type instead. Its parameter selects
the type. Imports carry the resolved handlers with the type, even through a
diamond. Neither the annotation name nor the handler is exported. Two files
can give the same annotation different meanings.

```elite
func putchar(code: Int) -> Int;
struct Tag { let code: Int; }
lifecycle @finish = onScopeExit(exclusive, 0);
@finish func closeTag(t: Tag) -> Void { putchar(t.code); }

func make() -> Tag {
    let tag = Tag(65);
    return tag;
}

func main() -> Int {
    let a = make();
    { let b = Tag(66); }
    return 0;
}
```

This prints `BA` on a host with `putchar`. The inner binding is released
first. Returning `tag` transfers its cleanup to the caller. The other exit
paths of `make` would still clean up any initialized locals they leave behind.

Each declaration specifies an event, a policy and a nonnegative priority.
For one type and event, `exclusive` permits only one handler. Multiple
`compose` handlers run in ascending priority order. Ties and mixed policies
are compile errors. The priority never changes the order of different objects.

| Event | When it runs |
|---|---|
| `onBindingCreated` | A local receives its initial value, after any copy handler. |
| `onBindingCopied` | A load supplies a new owner, including a copy of a borrowed parameter. |
| `onBindingMoved` | A direct return or checked move transfers an owning local to another binding. |
| `onScopeExit` | An owned value is released, including replaced values and temporaries. |

- A local registers its action after initialization. Automatic actions and
  explicit `defer` run together in reverse order on fallthrough, `return`,
  `break` and `continue`. A loop initializer lives until the loop exits.
- Ordinary arguments are borrowed. An owned temporary passed to a function
  is released after the call. Discarded owned results are also released.
- An exclusive `onBindingCopied` handler may return a fresh value of the same record type. It constructs the entire copy, including any managed fields. A Void handler keeps the usual field-wise protocol.
- An exclusive exit handler requires an `onBindingCopied` handler for
  copying. A composable exit observer alone leaves copying unrestricted. Replacing a local acquires the new value before releasing the old one.
- Fields and fixed array elements participate recursively. The record's drop
  hook runs before its fields are released in reverse order. Bind a managed
  temporary to a local before projecting a field or element.
- Managed locals require initialization. You can replace a writable local,
  its fields and its fixed array elements. For `slots[i++].value = next;`,
  the index is evaluated once. The incoming value is retained before the
  old field is dropped. Other fields keep their existing cleanup actions.
- With `import ownership;`, `let dst := src;` transfers ownership without
  copying. The destination can also be a field or fixed array element, as
  in [this example](../examples/ownership/managed/main.e). The source must
  be a whole owned local. Reinitialize a moved local in full before writing
  its fields. Managed replacement through pointers or borrowed parameters
  is unsupported.
- To take an owned value out of a field, use `import ownership;` and
  `let old = replace(slots[i++].item, Buffer(new Int(42)));`. The destination
  is evaluated once. The replacement is acquired before the old value moves
  to the caller. Discarding the result drops it immediately. A borrowed
  replacement still requires the usual copy permission. See the
  [heap example](../test/fixtures/ownership_cases/replace.e).

  See the [trace example](../examples/packages/managed_example/main.e). Cycle collection
  and unwinding after a trap are outside this protocol.

The [OO interface](../library/oo/api.e) defines its own annotation names.

```elite
lifecycle @retain = onBindingCopied(exclusive, 0);
lifecycle @drop = onScopeExit(exclusive, 0);
```

Its
[Elite implementation](../library/oo/src/objects.e) counts owners and calls
`ooDrop` when the last owner leaves scope. A manual `a.drop()` deliberately
invalidates every alias immediately, so omit it for normal scope cleanup.
Rebuild the library together with the interface to get the new retain and
release entry points.

### Ownership checks

Place the [ownership package](../library/ownership) under a marked project’s
`library/` directory or beside your application directory and add `import ownership;` in each checked file. The compiler reads
the grammar from the directory or `ownership.elp` and evaluates Elite rules during
translation. Run these checks from the repository root.

```sh
build/bin/elite --check examples/ownership/basic
build/bin/elite --check test/fixtures/ownership_cases/invalid/move.e  # expected conflict
```

Use `ref x` for shared access, `mut ref x` for exclusive access and
`let y := x;` to consume a binding. Borrowed parameters use the same modifiers.
The [example](../examples/ownership/basic/main.e) uses a shared reference for
the last time before mutating the owner. Fields and array elements share their
root variable's state. Only branches reaching a common continuation must agree. Raw pointer aliases
and automatic destruction are outside this check. Release allocations explicitly.

### Ownership data flow

The checker expands the statement CFG into ordered access events during
translation. It uses [solveFlow](../src/IR/DataFlow.h) twice. Backward liveness
keeps parent loans alive through reborrows and releases each loan on edges
where it has no future use. Forward analysis applies the imported Elite
rules, including `joinOwner` at merges. Loop backedges participate until
the state stabilizes. Exit edges run their own deferred actions.

For example, this function passes because the write exits the loop.
Changing `break` to `continue` would require another read through `v`.

```elite
import ownership;
func main() -> Int {
    let x = 1;
    let v = ref x;
    while (v > 0) { x = 2; break; }
    return x;
}
```

The analysis follows syntactic paths without proving relationships between
conditions. It runs while the translator still has the imported rules and
binding metadata. Module rewrites do not automatically rerun it.

### Mixing checked and ordinary source files

Run `build/bin/elite --check examples/ownership/interop/main.e` to check the
[three-file example](../examples/ownership/interop/main.e). An ordinary file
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

### Inspect bound functions

Import [compiler.ir](../library/compiler/README.md#compilerir) and use
`irFunction(irOf(compute))` for a uniquely named concrete runtime function.
The [example](../examples/compiler/typed.e) compares a direct call with its
target by symbol identity and replaces one argument in a verified copy.
Pass the copy to [functionOf](../examples/compiler/materialize.e) to create a separate callable definition. The original stays unchanged. Handles belong to the current
compilation and cannot inspect a definition that is still being built.

### Inspect code through Elite records

Import [compiler.model](../library/compiler/README.md) to inspect a quoted
function, its parameters and body, call arguments and binary expressions.
The [schema example](../examples/compiler/schema.e) checks
`Elite.FunctionDecl` and IR `FunctionDecl` through the catalog builtins.
The [example](../examples/compiler/inspect.e) extracts an argument without
resolving the callee. Source annotations retain their `Syntax`. Semantic
descriptions such as `fieldAt(describeRecord(T), 0).valueType` retain the
actual type in `identity`. These records are compile-time values. Importing
the library from ELP also restores the metadata record declarations.

### Inspect and rewrite syntax

A `Syntax` value preserves a tree and its lexical bindings. Use `quote { ... }`
to construct a tree, `literal(value)` to lift a compile-time scalar, and
`$(tree)` to insert the result. Use a named binding for intermediate trees.

```elite
func replaceRight(s: Syntax, n: Int) -> Syntax {
    if (s.kind == "Elite.BinaryExpr") {
        return s.withChild("right", literal(n));
    }
    return s;
}

func main() -> Int {
    let x = 40;
    let original = quote { x + missing() };
    let changed = replaceRight(original, 2);
    return $(changed);
}
```

The program returns 42. Only the inserted expression needs a definition for
each name it uses. A different local named x at the insertion site does not
change the binding saved by the quote.

| Operation | Result |
| --- | --- |
| `s.kind`, `s.line`, `s.column` | Qualified node kind and source position |
| `s.childCount`, `s[i]` | Child count and child in schema order, skipping scalar fields |
| `s.fieldCount`, `s.fieldName(i)` | Number of declared fields and name by zero-based index |
| `s.hasField(key)`, `s.fieldSize(key)` | Whether the schema declares the field and how many values are present |
| `s.fieldType(key)` | `child`, `text`, `integer` or `reference` |
| `s.fieldCard(key)` | `one`, `optional`, `many` or `oneOrMore` |
| `s.fieldTarget(key)`, `s.fieldMatch(key)` | Child category or kind, and `category` or `exactKind` |
| `syntaxKindCount()`, `syntaxKind(i)` | Registered syntax kinds in schema order |
| `syntaxFieldCount(kind)`, `syntaxFieldName(kind, i)` | Fields of a kind without constructing a node |
| `syntaxFieldType/Card/Target/Match(kind, key)` | Schema details for one field |
| `irKindCount()`, `irKind(i)`, `irFieldName(kind, i)` | IR constructor kinds and field names |

The bootstrap compiler answers the same catalog queries from generated schema tables.
| `s.text(key)`, `s.integer(key)` | A single String or Int64 value |
| `s.child(key, i)` | Child in a named field |
| `s.sortedByName(key)` | New tree with a repeated child field sorted stably by identifier spelling |
| `s.sameTree(other)` | Compare syntax structure and spelling, ignoring source ranges and lexical bindings |
| `s.withChild(key, replacement, i)` | New tree with one existing child replaced |
| `s.appendChild(key, replacement)`, `s.withoutChild(key, i)` | New tree with one child added or removed |

Keys and indices must be compile-time values. A trailing child index defaults
to zero. The [node schemas](../src/AST/EliteNodes.def) specify names, child
categories and cardinalities. Editing checks these constraints and keeps the
original tree intact. A replacement from a different capture environment
requires an expression field. Use a quote for fixed structure and bind the
result of each edit. A quoted block exposes its `statements` list, including
declarations. Inspecting a declaration does not register it in a module.

Syntax generators support compile-time `if` and `while` with Boolean conditions
and mutable Syntax locals. A local `let` can also hold a folded scalar
expression such as `let last = path.childCount - 1;`. Scalar bindings are
immutable during expansion. Branches have local bindings. Loop iterations
consume the expansion budget. These functions do not run arbitrary runtime code.

### Look up declarations at compile time

The [record generator](../examples/syntax/records/rules.e) receives a snapshot
of the current module. It looks up the generated record, then queries its body
for a field. Each query examines only the direct children of the supplied
`Syntax` value.

```elite
let record = unit.symbol("Elite.StructDecl", "Answer");
let field = record.child("body").symbol("Elite.VarDecl", "value");
```

- `scope.symbolCount(kind, name)` returns the number of matches, including zero.
- `scope.symbol(kind, name)` requires exactly one match.
- `scope.symbol(kind, name, index)` selects a zero-based occurrence in AST
  field and list order. For overloaded functions, inspect each declaration's
  parameters before choosing one.

Use constant strings for the exact registered kind and spelling. The kind
must have a required identifier child called `name`. The result keeps the
scope's lexical bindings. Queries do not descend into other scopes, follow
imports, resolve overloads by type or modify the compiler's symbol table.

### Rewrite nested syntax

```elite
func trimCalls(tree: Syntax) -> Syntax {
    return tree.rewrite("Elite.CallExpr", takeTwo);
}
```

The [rule](../examples/syntax/transform/rules.e) takes one `Syntax` value
and returns `Syntax`. Pass its unqualified name from the same compilation
unit. The compiler checks the registered node kind and callback signature
even when the tree contains no matches. Optional context arguments after
the rule must also be `Syntax` values. They are evaluated once and passed
after the matching node on each call. For example, the OO generator uses
`body.rewrite("Elite.CallExpr", invokeMethod, types, leaf, owner)` to keep
the concrete receiver and lexical owner separate.

Traversal visits children in field order before their parent, including
the root. Each occurrence is visited once. A replacement is final for that
pass. Splices are opaque and the original tree stays available. A new
expression from another lexical scope retains its bindings through a splice.
Other cross-scope child replacements are rejected. Each callback consumes
the usual compile-time evaluation budget.

### Bind an expression grammar to a generator

The [Transform grammar](../examples/syntax/transform/Transform.e) uses
`bind ir TrimCalls macro trimCalls` to translate an expression constructor into
`@trimCalls(...)`. The [Elite generator](../examples/syntax/transform/rules.e)
receives unevaluated Syntax operands. The existing `call` binding produces an
ordinary call. Target names follow normal macro lookup at the use site.

```sh
build/bin/elite --run examples/syntax/rewrite.e
echo $?  # 42
build/bin/elite --lib examples/syntax/transform -o transform.elp
```

The [ELP test](../test/ELP.cmake) imports this grammar and generator from the
archive.

### Bundled syntax rules

Each enabled module receives the program in `expand(program: Syntax) -> Syntax`.
The compiler runs Variant, OO and Result in that order before resolving packages.
A rule can use `node.children("arms")` to snapshot a field as a sequence,
including an empty field. In a rewrite callback, `node.parentKind` and
`node.parentField` identify the containing node and field. Both are empty
at the root. Bundled rules use `syntaxFresh("subject")` to allocate a reserved
name unique within the expansion.

The [Variant rules](../library/variant/src/rules.e) build the tag, payload
records, union, constructors and destructuring bindings. They also rewrite
constructor sites and resolve cases for construction and matching. OO rules
select implementations along the checked class hierarchy. Calls through
`self` start at the concrete class. Calls through `super` start at the parent
of the class defining the current body. The Variant rules ensure that the match
subject is evaluated once. [Result rules](../library/result/src/rules.e)
expand a local `?` initializer into a temporary, a failure return and
the original binding. All three extensions run before package resolution.

Native builds parse the bundled rules once at build time and embed ELP
syntax records. Cross builds embed the sources and parse them on first use.
Rebuild the compiler after editing a rules file. Only bundled rules can synthesize reserved names
with `syntaxIdentifier`. Ordinary packages use the public hooks below.

### Generate module declarations

The [records grammar](../examples/syntax/records/Records.e) binds two
statement constructors to [public Elite functions](../examples/syntax/records/rules.e)
from a directly imported package.

```elite
import records;
func readAnswer(box: Answer) -> Int { return unwrap(box); }
func main() -> Int { return readAnswer(answer(42)); }
getter Answer.value as unwrap;
record Answer(Int) via answer;
```

Run `build/bin/elite --run examples/syntax/declarations.e` and expect exit code 42.

1. `bind ir Record declarations makeRecord` passes the grammar arguments as
   `Syntax` values. The returned block replaces the request in place.
2. `bind ir Getter module makeGetter` prepends a `Syntax` block containing
   the resulting declarations to the grammar arguments. All module generators
   see the same snapshot, excluding imports and expansion requests. Their
   results are appended, so the getter can inspect a later record.
3. The compiler collects types and symbols in the receiving module. Ordinary
   forward references, duplicate checks and export rules apply.

Both functions return `Syntax`. Use `quote { ... }` with structs, enums,
unions, functions or constants. Imports, recursive requests and unresolved
splices are rejected. Return `syntaxError("message")` to diagnose a request.

`pattern.instantiate("RecordType", name, "Element", element)` substitutes
identifiers, named types and named argument labels simultaneously. Identifier positions require
identifiers. Type positions accept identifiers or type expressions. String
literals and inserted trees are left intact. Duplicate or unused keys fail.

### Compile-time evaluation

Use `const` for an immutable compile-time binding at file or block scope. Use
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

The evaluator interprets typed IR for integers, floating-point numbers,
strings and booleans. It supports numeric conversions, short-circuit logic,
direct calls, local updates, branches, loops and deferred cleanup.

[Fixed arrays](../examples/comptime/table.e) can be initialized, passed by value,
updated and returned inside an evaluation. Use `len` for the total number of
elements of a rectangular array. Each coordinate is bounds checked separately.
For example, `eval(score(buildTable(20)))` folds to 42 even when both functions
come from an ELP.

Use `let cfg = eval(makeConfig(38));` to embed a [record with nested arrays](../examples/comptime/records/main.e).
The evaluator rebuilds typed aggregate expressions from the computed fields.
Runtime code can read or modify the resulting local. Copying shared storage
on a write and expanding the result both charge the evaluation budget per
element. Tuple results are supported at the typed IR and LLVM layers only.
`const` also accepts generated types and aggregate constants. Managed results, unions, runtime
storage, external calls, indirect calls, heap arrays and array slices are
unavailable during evaluation.
Each source module has a budget of 100,000 evaluation steps and calls may nest
64 levels. Evaluation errors are reported by `--check`.

#### Computing fixed array types

A function returning `Type` can mix type parameters and scalar arguments.
Use `arrayOf(T, n)` for a vector or `arrayOf(T, rows, columns)` for a
rectangular array. Each dimension must fold to a non-negative integer.
The generated type is identical to the corresponding fixed array type.

```elite
func square(T: Type, side: Int) -> Type {
    return arrayOf(T, side, side);
}
let Grid = square(Int, 1 + 1);
```

Bind the result with `let` when arguments include values. A type-only call
can appear directly in a signature, as in `shapes.firstField(Sample)`.
[Type generators](../examples/comptime/types/shapes.e) can inspect caller
types with `fields(T)[i].type`. The field index must fold to an integer.
Generators are exported by default. Mark local helpers `@private`.
ELP preserves the generator syntax for evaluation at the import site.

#### Generating record layouts

`recordOf(name, type, ...)` accepts one or more pairs of compile-time strings
and types. Names must be distinct identifiers. Every field is writable.
The result is a type with a constructor that takes fields in declaration order.

```elite
let Result = recordOf("sample", Int, "valid", Bool);
let value = eval(Result(42, true));
```

The [projection example](../examples/comptime/projection/main.e) passes a
field name and an input record to an imported generator. Repeated calls in
the same defining module share a type when field names, order and types
match. This also applies to previously generated layouts restored from ELP.
Different modules and explicitly declared structs retain separate identities.

To choose fields in a compile-time loop, start with `fields()` or an existing
`fields(T)` list. Each `append(name, type)` returns a new list. Bind that
result to keep the change. Earlier lists retain their original contents.

```elite
func integers(T: Type, prefix: String) -> Type {
    let input = fields(T);
    let output = fields();
    for (let i = 0; i < input.length; i++) {
        let f = input[i];
        if (isInteger(f.type)) {
            output = output.append(prefix + f.name, f.type);
        }
    }
    return recordOf(output);
}
```

`recordOf(list)` requires a nonempty list with distinct field names.
It uses the same ordered names and types as the pair form. It generates
writable fields, including when the source contains read-only fields.
An appended descriptor has no offset until a layout exists. Query
`fields(Result)[i].offset` on the resulting type. See the
[complete example](../examples/comptime/columns/main.e).

### Traversing and rewriting typed IR

Include [IR/Traversal.h](../src/IR/Traversal.h) and link `Elite`. Use `IR::forEachChild`
for direct structural edges. `IR::walk` visits each occurrence in preorder by
default. Pass `IR::WalkOrder::PostOrder` for children first. A shared cleanup
can occur on several exit paths. Symbols, types and operation descriptors
are metadata. Structural order follows constructor fields, so a control-flow
analysis must still model branches, short circuits and loop execution.

Given a module and a literal from its context, this pass replaces that
literal by identity wherever it appears.

```cpp
const auto& updated = IR::rewrite(ctx, module,
    [&](const IR::IRNode& n) -> const IR::IRNode& {
        if (&n == &original) return ir.integer(i32, 42);
        return n;
    });
```

The callback sees children already rewritten and runs once per original node.
Use the supplied node for a no-op. Return a node owned by the same context.
The pass preserves sharing, reuses unchanged subtrees and records the old
node ID in `origin.generatedFrom` on rebuilt ancestors. Replacement subtrees
are verified without running the callback again.

`IR::verify` checks structural invariants after translation and rewriting and
before LLVM lowering. Verify a complete function to check return and loop
targets. Passes that change effects or bindings must separately recompute
affected analyses such as ownership. Add new structural node kinds to the
constructor schema in [Nodes.def](../src/IR/Nodes.def) and test both
identity and changed rewrites in [ir.cpp](../test/ir.cpp).

[Schema.h](../src/IR/Schema.h) exposes `kindOf`, `visit` and `rewriteTyped` for
overloaded C++ visitors. Use `rewriteWithOriginal` to consult an analysis keyed
by the original node while constructing a replacement from updated children.

Golden files accept `>>> typed-ir` for a translated statement block. The
`IR::print(const IRNode&)` overload assigns local numbers to nodes and bindings,
so shared nodes print once. Existing `>>> ir` tests still print the linear
front-end program. `CodeGen::emitIR` produces LLVM text.

Run `build/bin/elite --emit-ir examples/generics/main.e` to inspect typed IR
after expansion and the default module passes. A source directory also works.
`IR::printModules` shares node numbers (`%N`) and binding numbers (`@name#N`)
across the input and its dependencies, including imported ELP modules. Follow
a call to its declaration by matching the binding number within the dump.
The text includes signatures, operations and source locations. It requires
no LLVM backend. Use `--emit-llvm` for lowered code and `--inspect` for package metadata.

Translation and verification share `IR::typeGuard`. When verifying a function,
a `TypeViewExpr` must match the descriptor comparison on the path to the view.
Reusing a node on another path does not transfer the proof.

### Running module passes

The [pass manager](../include/Elite/Translater/PassManager.h) runs the
`module` pipeline after translation, once per module after late specializations
have been added. The default pipeline verifies the module and checks definite assignment. To enable
statement-level unreachable code elimination, register the pass before translation.

```cpp
#include "Translater/IRTranslate.h"
#include "Translater/Optimize.h"

Elite::Translater::IRTranslate translator;
translator.passes.add("prune", Elite::Translater::pruneUnreachable);
```

Use `addCheck` for read-only checks. Both registration methods take an optional
pipeline name as the last argument. Invoke other pipelines explicitly with
`passes.run(ctx, module, name)`. The old macro-oriented `RunPassList` API has
been retired. Callbacks run in registration order and failures identify the stage.

A callback gets the input through `analyses.module()`. Use
`analyses.get<IR::ControlFlowAnalysis>()` with [ControlFlow.h](../src/IR/ControlFlow.h)
to request per-function control-flow graphs. A new module must retain the
context and module symbol. The manager verifies it and clears cached analyses
before continuing. Analysis references expire on replacement or when the run
ends. The cache covers analyses requested through this API. It does not refresh
the translator's separate ownership facts.

The CFG treats expressions as atomic and models both outcomes of a condition.
It tracks cleanup occurrences separately on each exit. Lower exception and
extension statements before requesting this analysis.

### Variable data flow

A scalar or pointer local must be assigned on every incoming path before a read,
update or address-taking operation. A loop with a test at the top may run zero
times. A returning branch contributes no facts to the following statement.
For example, removing the `else` below leaves a path with no definition of `x`.

```elite
func choose(flag: Bool) -> Int {
    let x: Int;
    if (flag) { x = 42; } else { x = 7; }
    return x;
}
```

[VariableFlow.h](../src/Translater/VariableFlow.h) provides four cached analyses.
Request them with `analyses.get<T>()` inside a module pass. Results use function
symbol identity as the key. Within a function, use the same access point index
across the following tables.

| Analysis | Result |
| --- | --- |
| `VariableAccessAnalysis` | CFG expanded into ordered accesses, with separate points for short circuits, updates and each cleanup occurrence |
| `DefiniteAssignment` | `in` and `out` sets of bindings assigned on every path |
| `Liveness` | `in` and `out` sets of bindings whose value may be read before replacement |
| `ReachingDefinitions` | `in` maps bindings to possible definition sites. `useDefs` and `defUses` link reads and writes in both directions |
| `SSAAnalysis` | `readVersion` and `writeVersion` map access points to optional function-local version IDs. Each version records its defining point, predecessor inputs, reads and phi users |

In a module pass, request `const auto& ssa = a.get<SSAAnalysis>().at(&fn);`
where `fn` is a function symbol with a body. For a promoted read at point
`p`, `ssa.versions.at(ssa.readVersion.at(p).value())` identifies its definition.
A nonempty `incoming` maps reachable predecessor points to phi operands.
Live joins may retain trivial phis. Check `excluded` for address-taken bindings,
partial writes, potentially uninitialized reads, structs, arrays and tuples.
This analysis leaves the typed module unchanged.

Missing input facts mark unreachable points. Analysis dependencies share one
graph per module version. The manager clears cached results and rechecks
definite assignment after a transform returns a different module.

#### Checking accesses from Elite

Place [dataflow](../examples/packages/dataflow/rules.e) beside the application package
and add `import dataflow;` at file scope. Try the [example](../examples/packages/dataflow_example/main.e)
with `build/bin/elite --check examples/packages/dataflow_example`. A provider exports one
function with this signature.

```elite
func checkAccess(name: string, kind: Int, assigned: Bool, liveAfter: Bool,
                 definitions: Int, uses: Int) -> Bool {
    return true;
}
```

The compiler evaluates the function at compile time for each reachable access.
Returning false rejects that site. Kinds 1 through 5 mean declaration without
initializer, definition, read, address or borrow, and partial write, respectively.
Parameters and captures start with a definition. `assigned` describes the binding
before the access. `liveAfter` describes it afterwards. The two counts report
incoming definitions for a use and reachable uses of a definition. The example
policy rejects unused definitions except names beginning with an underscore.
The callback receives a summary, while C++ passes can inspect the complete links.

Analysis uses binding identity even when names shadow one another. It treats
fields and fixed array elements as partial accesses to a root. A partial write
retains earlier possible definitions. Automatic diagnostics skip aggregate
initialization. Pointer aliases, writes through calls and correlations between
conditions are outside this model. The compiler conservatively requires
initialization before passing a local by address.

#### Inspecting values and escapes

An imported dataflow policy can also define this optional function alongside
`checkAccess`. This example rejects a possible escape of a binding named `local`.

```elite
func checkValue(name: string, kind: Int, known: Bool, low: Int, high: Int,
                escapes: Bool) -> Bool {
    return name != "local" || !escapes;
}
```

The interval is inclusive. It describes the value after a definition and before
other accesses on feasible paths. Ignore both zero placeholders when `known`
is false. A known singleton represents a constant. A call can retain a pointer
even when the callee returns a scalar, so passing an address can set `escapes`.
Taking an address alone prevents constant substitution but need not imply escape.

C++ passes can request `RangeAnalysis`, `ConstantPropagation` and `EscapeAnalysis`
from `ModuleAnalyses` using [ValueFlow.h](../src/Translater/ValueFlow.h).
Range analysis handles Bool, signed integers up to 32 bits and unsigned integers
up to 31 bits. It narrows comparisons on branches, merges intervals at joins,
and widens at loops using comparison constants. Possible overflow loses the fact.
Escape analysis follows reference assignments within a function without regard
to statement order. Treat its results as advisory for allocation decisions.

Register `pm.add("constants", propagateConstants)` to replace direct loads whose
feasible occurrences all agree. This optional pass preserves side effects and
bounds checks. The default pipeline leaves loads intact.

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
Prefix and postfix updates evaluate a writable numeric or typed pointer
place once. Prefix returns the new value and postfix returns the old value. Exceptions and dynamic dispatch are outside this subset.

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

In [examples/interop/interop.e](../examples/interop/interop.e), the prototype
`func adjustScore(x: Int) -> Int;` declares a function supplied by the host.
The Elite function `score` calls it after doubling its input. With LLVM 23
and a C compiler on Linux, run the following from the repository root.

```sh
build/bin/elite --emit-c-header examples/interop/interop.e > score.h
build/bin/elite --emit-llvm examples/interop/interop.e > score.ll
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
declarations when the record is used only through pointers. The caller supplies
the matching layout in that case. Use C-compatible names and a matching host ABI.

### C records, callbacks and variadic imports

```elite
struct Pair { let x: Int; let y: Int; }
func change(p: Pair) -> Pair;
@c func bounce(p: Pair) -> Pair { return change(p); }

func visit(f: CFn(Int, Int), x: Int) -> Int;
func run() -> Int { return visit((x: Int) => x + 1, 41); }
func printf(format: String, ...) -> Int;
```

On x86-64 Linux, bodyless declarations use the C ABI. Mark Elite definitions
that exchange records by value with `@c`. Ordinary record definitions used
in function signatures otherwise retain Elite calling conventions. The header
generator emits complete definitions for records used by value. Use nonempty,
naturally aligned records containing C scalars, pointers or nested plain records.
Keep lifecycle-managed values, arrays, slices, closures, packed layouts and
bit-fields out of these records.

`CFn(A, B, R)` is a single C function pointer with two arguments and result
`R`. Use `CFn(R)` for no arguments. Pass a matching C ABI function or a
noncapturing lambda. Use `@c` for private callbacks. Test optional pointers
against `null` before calling them. Keep the defining module loaded while C
holds the pointer. A captured `Fn` has an environment that C cannot supply.

A variadic import requires at least one fixed parameter. Call it directly.
Extra arguments are scalar. Bool and narrow integers promote to Int, Float32
to Float. The caller must match the C format or tag contract. Variadic
definitions and variadic callback pointers are unsupported.

The [Elite example](../examples/interop/c_abi.e) and [C test](../test/CAbi.c) build together
in the CInterop test. Run `ctest --test-dir build -R CInterop --output-on-failure` with
LLVM 23 llc and a C compiler available.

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

## Strings

`string` and `String` name the same built-in primitive. String literals have this type without an import. Reflection returns the canonical name `String` for both spellings.

[Run the greeting example](../examples/basics/strings.e) with `build/bin/elite --run examples/basics/strings.e`. It returns 69, the byte value of the first E in Elite.

String literals preserve spaces and UTF-8 bytes. Use `\n`, `\r`, `\t`, `\"` and `\\` for escapes. Embedded NUL bytes are unsupported. Concatenation uses `+`. Comparisons use lexicographic byte order, without Unicode normalization.

`len(s)` returns an `Int` byte count. `s[i]` reads a `Byte` at a zero-based offset. Indexing checks the bounds and excludes the terminator. For example, `len("猫")` is 3. Both length and indexing scan to the terminator. `const` and `eval` support these operations at compile time.

The C ABI uses non-null, NUL-terminated pointers. Use `@c` for String exports. C inputs are copied into Elite values. Pointers passed to C are valid for the call only. Release an exported String result from C with `void elite_string_free(const char *)`. External C results are borrowed and copied on import. The runtime uses `@native` declarations for functions that exchange native Elite values. The JIT provides the concatenation helper automatically. When linking emitted object files that call `elite_string_concat`, use a C++ linker and include `build/lib/libruntime.a` on Linux.

## String and array slices

[Run the slice example](../examples/basics/slices.e) with `build/bin/elite --run examples/basics/slices.e`. It returns 42.

| Expression | Range |
| --- | --- |
| `a[i:j]` | From i up to, excluding, j |
| `a[:j]` | First j bytes or elements |
| `a[i:]` | From i to the end |
| `a[:]` | Entire sequence |

The source, lower bound and upper bound are evaluated once in that order. Bounds must satisfy `0 <= i <= j <= len(a)`. Equal endpoints give an empty result. Invalid constant bounds produce diagnostics when known. Dynamic violations trap.

String slices return immutable strings. Offsets count bytes, so slicing through a UTF-8 character can produce invalid UTF-8. Choose code point boundaries for text. String slices work in `const` and `eval`. Runtime results own a copy of the requested bytes. Link the runtime library when emitted code calls `elite_string_slice`.

Fixed and heap array slices borrow the original elements. Each view holds a pointer and a length. Rectangular arrays use row-major linear offsets. Slicing a view adjusts the pointer and length again. Only the original heap allocation needs `delete[]`. Keep it alive until the last use of every view. A local view cannot be returned as an owning array, captured by a closure or rebound. Elements with custom lifecycle handlers are currently unsupported.

With `import ownership`, a writable source gives a named view an exclusive loan of the entire array. Read-only sources allow shared loans. A subview extends the parent loan until its own last use. The checker rejects conflicting accesses, moves and deletion during the loan. Without this import, the caller must enforce the lifetime.

```elite
let a = [10, 20, 30];
let b = a[1:];
b[0] = 99;
return a[1];  // 99
```
