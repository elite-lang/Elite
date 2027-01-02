set(root "${CMAKE_CURRENT_BINARY_DIR}/standard-library")
file(MAKE_DIRECTORY "${root}")
file(WRITE "${root}/stdin" "Elite\r\n\n42")
function(run file code expected)
    execute_process(COMMAND "${ELITE}" --run "${file}"
        WORKING_DIRECTORY "${root}" INPUT_FILE "${root}/stdin"
        RESULT_VARIABLE status OUTPUT_VARIABLE output ERROR_VARIABLE errors)
    if(NOT status STREQUAL code OR NOT output STREQUAL expected)
        message(FATAL_ERROR "${file} returned ${status}, expected ${code}. stdout=[${output}] ${errors}")
    endif()
endfunction()
run("${SOURCE}/examples/stdlib/stdlib.e" 0 "sum = 42\n")
run("${SOURCE}/test/fixtures/stdlib/core.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/containers.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/io.e" 42 "Elite42\n")
run("${SOURCE}/test/fixtures/stdlib/bytes.e" 42 "")

# A local package wins over the embedded fallback.
file(MAKE_DIRECTORY "${root}/local/std")
file(WRITE "${root}/local/std/math.e" "func min(a: Int, b: Int) -> Int { return 42; }")
file(WRITE "${root}/local/main.e" "import std.math; func main() -> Int { return std.math.min(1, 2); }")
run("${root}/local/main.e" 42 "")

run("${SOURCE}/examples/stdlib/snapshots.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/collections.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/vector_value.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/vector_lifetime.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/values.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/inline_option.e" 42 "")
file(WRITE "${root}/inline_ir.e" [=[
specialize Maybe = std.Option(Int);
specialize Answer = std.Result(Int, String);
func main() -> Int {
    let a = someMaybe(42);
    let b = a;
    let c = okAnswer(42);
    let d = c;
    return b.getOr(0) + d.valueOr(0) - 42;
}
]=])
execute_process(COMMAND "${ELITE}" --emit-ir "${root}/inline_ir.e"
    OUTPUT_VARIABLE inline_ir RESULT_VARIABLE inline_status COMMAND_ERROR_IS_FATAL ANY)
if(NOT inline_status EQUAL 0 OR inline_ir MATCHES "AllocateExpr" OR
   NOT inline_ir MATCHES "Maybe\\$Payload" OR NOT inline_ir MATCHES "Answer\\$Payload")
    message(FATAL_ERROR "Option/Result did not stay inline:\n${inline_ir}")
endif()
run("${root}/inline_ir.e" 42 "")

file(WRITE "${root}/names.e" "specialize Names = std.Set(String);")
file(WRITE "${root}/client.e" [=[
import names;
func main() -> Int {
    let a = makeNames();
    a.add("Expr");
    let b = a.clone();
    a.clear();
    if (b.contains("Expr") && a.size() == 0) { return 42; }
    return 1;
}
]=])
run("${root}/client.e" 42 "")

function(reject program reason)
    file(WRITE "${root}/bad.e" "${program}")
    execute_process(COMMAND "${ELITE}" --check "${root}/bad.e"
        RESULT_VARIABLE status ERROR_VARIABLE errors)
    if(NOT status STREQUAL "1" OR NOT errors MATCHES "${reason}")
        message(FATAL_ERROR "Expected ${reason} for ${program}, got ${status} ${errors}")
    endif()
endfunction()
reject("specialize M = std.Map(String);" "wrong type argument count")
reject("specialize M = std.NoSuchTemplate(Int);" "not a standard template")
reject("specialize M = std.Vector(Void);" "Invalid heap array type")
reject("specialize V = std.Vector(Int); func bad() -> Void { let v = makeV(); v.push(true); }" "type mismatch")

run("${SOURCE}/test/fixtures/stdlib/text.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/string_lifetime.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/borrow_text.e" 42 "")
reject("func bad(s: Slice(UInt8)) -> Void { s[0] = UInt8(1); }" "Invalid assignment")
reject("func bad() -> Void { let bytes = view(\"text\"); bytes[0] = UInt8(1); }" "Invalid assignment")
reject([=[func bad() -> Int { let s = "short"; let v = view(s); s = ""; return len(v); }]=] "conflicting borrow")
reject([=[func bad() -> Int { let s = "longer than 14 bytes"; let v = view(s); let sub = v[1:]; s = ""; return len(sub); }]=] "conflicting borrow")
reject([=[
func change(s: *String) -> Int { *s = ""; return 0; }
func bad() -> Int { let s = "some text"; let v = view(s)[change(&s):]; return len(v); }
]=] "conflicting borrow")
reject([=[func bad() -> Slice(UInt8) { let s = "local"; return view(s); }]=] "Slice")
run("${SOURCE}/test/fixtures/stdlib/convert.e" 42 "")
file(MAKE_DIRECTORY "${root}/pkg" "${root}/pkg2")
run("${SOURCE}/test/fixtures/stdlib/fs.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/floats.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/time.e" 42 "")
if(UNIX)
    file(CREATE_LINK "../pkg2" "${root}/pkg/link" SYMBOLIC)
    file(CREATE_LINK "../no-such-path" "${root}/pkg/broken" SYMBOLIC)
    run("${SOURCE}/test/fixtures/stdlib/symlink.e" 42 "")
endif()

file(MAKE_DIRECTORY "${root}/library/std/modules/subdir.e")
file(WRITE "${root}/library/std/modules/z.e" "")
file(WRITE "${root}/library/std/modules/a.e" "")
file(WRITE "${root}/library/std/modules/readme.txt" "")
if(UNIX)
    file(CREATE_LINK "a.e" "${root}/library/std/modules/linked.e" SYMBOLIC)
endif()
run("${SOURCE}/examples/stdlib/sources.e" 0 "a\nz\n")

set(argsSource "${SOURCE}/test/fixtures/stdlib/process.e")
execute_process(COMMAND "${CMAKE_COMMAND}" -E env
    "ELITE_STDLIB_HOST_ENV=host-ok" "ELITE_STDLIB_EMPTY_ENV="
    "${ELITE}" --run "${argsSource}"
    WORKING_DIRECTORY "${root}" INPUT_FILE "${root}/stdin"
    RESULT_VARIABLE status OUTPUT_VARIABLE output ERROR_VARIABLE errors)
if(NOT status STREQUAL "42" OR NOT output STREQUAL "")
    message(FATAL_ERROR "${argsSource} returned ${status}, expected 42. stdout=[${output}] ${errors}")
endif()
set(program "${CMAKE_COMMAND}" -E env
    "ELITE_STDLIB_HOST_ENV=host-ok" "ELITE_STDLIB_EMPTY_ENV="
    "${ELITE}" --run "${argsSource}" --)
include("${CMAKE_CURRENT_LIST_DIR}/ProcessArgs.cmake")

run("${SOURCE}/test/fixtures/stdlib/result.e" 42 "")
run("${SOURCE}/examples/stdlib/results.e" 42 "")
set(result "specialize R = std.Result(Int, String);")
set(tryResult "import library.result; ${result}")
reject("${result} func f() -> R { let x = okR(1)?; return okR(x); }" "unexpected input")
reject("${tryResult} func f() -> Int { let x = okR(1)?; return x; }" "errInt")
reject("${tryResult} func f() -> R { let x = 1?; return okR(x); }" "type mismatch")
reject("${tryResult} specialize S = std.Result(Int, Bool); func f() -> S { let x = okR(1)?; return okS(x); }" "type mismatch")

run("${SOURCE}/examples/stdlib/arena.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/arena.e" 42 "")
reject("import std.memory; specialize Items = std.Vector(Int); specialize Nodes = std.Arena(Items);" "lifecycle handlers")
reject("import std.memory; specialize Nodes = std.Arena(Int, Int);" "wrong type argument count")

run("${SOURCE}/examples/stdlib/hash.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/hash.e" 42 "")
reject("import std.hash; specialize Bad = std.HashMap(Int);" "wrong type argument count")
reject("import std.hash; specialize Bad = std.HashSet(Int, Int);" "wrong type argument count")

run("${SOURCE}/examples/stdlib/worklist.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/algorithms.e" 42 "")
reject("specialize Bad = std.Deque(Int, Int);" "wrong type argument count")

# Named results retain distinct identities even when their fields match.
file(WRITE "${root}/records.e" [=[
import std.records;
import std.map;
import std.strings;
import std.vector;
func score(x: ParsedInt) -> Int { return x.value; }
func score(x: MapResult) -> Int { return x.value * 2; }
func score(x: VectorResult) -> Int { return x.value * 3; }
func main() -> Int {
    let pair = ValuePair("name", 7);
    let m = stringMap();
    m.put(pair.first, pair.second);
    let v = vector();
    v.push(pair.second);
    return score(parseInt("7")) + score(m.get(pair.first)) + score(v.pop());
}
]=])
run("${root}/records.e" 42 "")

file(COPY "${SOURCE}/library/ownership" DESTINATION "${root}")
file(MAKE_DIRECTORY "${root}/moves")
file(WRITE "${root}/moves/main.e" [=[
import ownership;
specialize Numbers = std.Vector(Int);
specialize Queue = std.Deque(Numbers);
specialize Batch = std.Pair(Numbers, Int);
func main() -> Int {
    let numbers = makeNumbers();
    numbers.push(41);
    let batch = Batch(numbers, 1);
    let moved := batch;
    let q = makeQueue();
    q.pushBack(moved.first);
    let dst = makeQueue();
    dst := q;
    let items = dst.frontOr(makeNumbers());
    dst.clear();
    return items.getOr(0, 0) + moved.second;
}
]=])
run("${root}/moves/main.e" 42 "")

# Destruction through nested fields must not consume the parent container.
file(WRITE "${root}/moves/storage.e" [=[
import ownership;
import std.hash;
import std.memory;
specialize Pool = std.Arena(Int);
specialize Table = std.HashMap(Int, Int);
specialize Answer = std.Result(Int, Int);
func main() -> Int {
    let pool = makePool();
    let id = pool.create(40);
    let arena := pool;
    let table = makeTable();
    table.put(1, arena.getOr(id, 0));
    let moved := table;
    let answer = okAnswer(moved.getOr(1, 0) + 2);
    let output := answer;
    return output.valueOr(0);
}
]=])
run("${root}/moves/storage.e" 42 "")

run("${SOURCE}/examples/stdlib/templates.e" 42 "")
run("${SOURCE}/examples/stdlib/template_values.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/template_constants.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/template_expressions.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/template_scalars.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/template_arrays.e" 42 "")
run("${SOURCE}/examples/stdlib/template_dependent.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/template_dependent.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/template_inference.e" 42 "")
set(inferred "template Both(T: Type, n: Int, a: [T; n], b: [T; n]) { struct Self { let x: T; } }")
reject("${inferred} specialize Bad = Both([1], [2, 3]);" "Conflicting lengths for n")
reject("${inferred} specialize Bad = Both([1], [true]);" "Conflicting types for T")
reject("template Sized(n: Int, a: [Int; n + 1]) { struct Self { let x: Int; } }
specialize Bad = Sized([1, 2]);" "Cannot infer length: n")
set(dependent "template Init(T: Type, n: Int, data: [T; n]) { struct Self { let x: T; } }")
reject("${dependent} specialize Bad = Init(Int, 2, [1]);" "Array length mismatch")
reject("${dependent} specialize Bad = Init(Bool, 2, [true, 1]);" "Array element type mismatch")
set(pair "template Pair(items: [Int; 2]) { struct Self { let x: Int; } }")
reject("${pair} specialize Bad = Pair([1]);" "Array length mismatch")
reject("${pair} specialize Bad = Pair([true, 1]);" "Array element type mismatch")
reject("${pair} func bad(a: [Int; 2]) -> Int { return Pair(a)(0).x; }" "Runtime binding: a")
reject("${pair} func read(x: Pair([1, 2])) -> Int { return x.x; }
func bad(x: Pair([2, 1])) -> Int { return read(x); }" "Argument type mismatch")
set(limit "template Limit(n: Int) { struct Self { let x: Int; } }")
reject("${limit} func f(x: Limit(1)) -> Int { return x.x; }
func bad(x: Limit(2)) -> Int { return f(x); }" "Argument type mismatch")
reject("${limit} const n = 2; func bad(n: Int) -> Int { return Limit(n)(0).x; }" "requires a compile-time Int")
reject("${limit} specialize Bad = Limit(true);" "Expected Int, got Bool")
reject("template Wrong(x: UInt8) { struct Self { let x: Int; } }
specialize Bad = Wrong(256);" "out of range")
reject("template Scale(v: Float) { struct Self { let x: Int; } }
func read(x: Scale(0.0)) -> Int { return x.x; }
func bad(x: Scale(-0.0)) -> Int { return read(x); }" "Argument type mismatch")
run("${SOURCE}/test/fixtures/stdlib/template_identity.e" 42 "")
set(wrap "template Wrap(T: Type) { struct Self { let value: T; } }")
reject("${wrap} func read(x: Wrap(Int)) -> Int { return x.value; }
func bad(x: Wrap(UInt32)) -> Int { return read(x); }" "Argument type mismatch")
reject("${wrap} specialize Other = Wrap(Int32);
func read(x: Wrap(Int)) -> Int { return x.value; }
func bad(x: Other) -> Int { return read(x); }" "Argument type mismatch")
run("${SOURCE}/test/fixtures/stdlib/template_binding.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/template_calls.e" 42 "")
run("${SOURCE}/examples/stdlib/template_namespace.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/template_defaults.e" 42 "")
run("${SOURCE}/examples/stdlib/template_platform.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/template_control.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/template_fields.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/template_functions.e" 42 "")
set(family "template Family(T: Type) {
    struct Point { let x: T; }
    @private func hidden(p: Point) -> T { return p.x; }
    func read(p: Point) -> T { return hidden(p); }
}")
reject("${family} specialize A = Family(Int); specialize B = Family(Int);
    func main() -> Int { return A.read(B.Point(42)); }" "Argument type mismatch")
reject("${family} specialize A = Family(Int);
    func main() -> Int { return A.hidden(A.Point(42)); }" "Private declaration")
reject("${family} specialize Point = Family(Int);
    func main() -> Int { return Point(42).x; }" "Unknown function")
reject("template Cell(T: Type) { struct Self { let x: T; } }
func bad() -> Int { return Cell(Int, String)(0).x; }" "line 2: Cell has wrong type argument count")
reject("template Cell(T: Type) { struct Self { let x: T; } } func bad() -> Int { return Cell(1 + 2)(0).x; }" "Expected template type argument")
reject("template Bad(T: Type, T: Type) { struct Self { let v: T; } } specialize X = Bad(Int, Int);" "duplicate parameters")
run("${SOURCE}/test/fixtures/stdlib/nested.e" 42 "")
reject("template Loop(T: Type) { specialize __Again = Loop(T); } specialize X = Loop(Int);" "cyclic template dependency")
reject("template Single(T: Type) { struct Self { let x: T; } } specialize Bad = Single(Int, Int);" "wrong type argument count")
reject("specialize Nested = std.Vector(std.HashMap(Int));" "wrong type argument count")

file(WRITE "${root}/wrappers.e" [=[
struct Box(T: Type) { let item: T; }
struct Wrap(T: Type) { let box: Box(T); }
]=])
file(WRITE "${root}/nested-client.e" [=[
import wrappers;
func main() -> Int {
    let w = wrappers.Wrap(wrappers.Box(42));
    return w.box.item;
}
]=])
run("${root}/nested-client.e" 42 "")
reject("import wrappers; struct Both(T: Type) { let x: wrappers.Box(T); let y: T; } func f() -> Int { let b = Both(wrappers.Box(1), false); return 0; }" "Conflicting types for Both.T")
reject("struct Box(T: Type) { let value: T; } specialize B = Box(Int); struct Wrap(T: Type) { let x: Box(T); } func f() -> Int { let w = Wrap(B(1)); return 0; }" "Expected record application")

# Closed anonymous applications use one type, constructor and set of hooks.
# Different spellings and a different order of instantiation must not matter.
file(MAKE_DIRECTORY "${root}/shared/app" "${root}/shared-elp")
file(WRITE "${root}/shared/rows.e" [=[
func read(v: std.Vector(Int)) -> Int { return v.getOr(0, 0); }
func create() -> std.Vector(Int) {
    let v = std.Vector(Int)();
    v.push(21);
    return v;
}
]=])
file(WRITE "${root}/shared/app/main.e" [=[
import rows;
func main() -> Int {
    let other = std.Vector(String)();
    let v = std.Vector(Int32)();
    v.push(21);
    let w: std.Vector(Int) = rows.create();
    return rows.read(v) + w.getOr(0, 0) + other.size();
}
]=])
run("${root}/shared/app/main.e" 42 "")
execute_process(COMMAND "${ELITE}" --lib "${root}/shared/rows.e" -o "${root}/shared-elp/rows.elp"
    COMMAND_ERROR_IS_FATAL ANY)
file(COPY "${root}/shared/app/main.e" DESTINATION "${root}/shared-elp")
run("${root}/shared-elp/main.e" 42 "")
reject("func read(v: std.Vector(Int)) -> Int { return v.size(); }
func bad() -> Int { return read(std.Vector(String)()); }" "Argument type mismatch")
reject("specialize Numbers = std.Vector(Int);
func read(v: std.Vector(Int)) -> Int { return v.size(); }
func bad() -> Int { return read(makeNumbers()); }" "Argument type mismatch")

# Nested instances retain the package of a nominal leaf, including through ELP.
set(nested "${root}/nested-identity")
file(MAKE_DIRECTORY "${nested}/app" "${nested}/client" "${nested}/shadow")
file(WRITE "${nested}/.elite-root" "")
file(WRITE "${nested}/model.e" "struct Item { let value: Int; }")
file(WRITE "${nested}/rows.e" [=[
import model;
func read(v: std.Vector(std.Vector(model.Item))) -> Int {
    let row = v.getOr(0, std.Vector(model.Item)());
    return row.getOr(0, model.Item(0)).value;
}
]=])
file(WRITE "${nested}/app/main.e" [=[
import rows;
import model;
func main() -> Int {
    let row = std.Vector(model.Item)();
    row.push(model.Item(42));
    let matrix = std.Vector(std.Vector(model.Item))();
    matrix.push(row);
    return rows.read(matrix);
}
]=])
run("${nested}/app/main.e" 42 "")
execute_process(COMMAND "${ELITE}" --lib "${nested}/rows.e" -o "${nested}/client/rows.elp"
    COMMAND_ERROR_IS_FATAL ANY)
file(COPY "${nested}/app/main.e" DESTINATION "${nested}/client")
file(COPY "${nested}/app/main.e" DESTINATION "${nested}/shadow")
run("${nested}/client/main.e" 42 "")
file(COPY "${nested}/model.e" DESTINATION "${nested}/shadow")
execute_process(COMMAND "${ELITE}" --check "${nested}/shadow/main.e"
    RESULT_VARIABLE status ERROR_VARIABLE errors)
if(NOT status STREQUAL "1" OR NOT errors MATCHES "Argument type mismatch")
    message(FATAL_ERROR "A shadowed model.Item must remain distinct. Got ${status} ${errors}")
endif()

# Provider-bound containers work with imports restored from source or ELP.
set(bound "${root}/bound")
file(MAKE_DIRECTORY "${bound}/app" "${bound}/client")
file(WRITE "${bound}/.elite-root" "")
file(WRITE "${bound}/model.e" "struct Item { let value: Int; }")
file(WRITE "${bound}/tables.e" [=[
import std.hash;
import std.memory;
import model;
func read(m: std.HashMap(String, std.HashSet(Int)), pool: std.Arena(Int), id: ArenaId,
          items: std.Vector(Item)) -> Int {
    let seen = m.getOr("ids", std.HashSet(Int)());
    if (!seen.contains(7)) { return 0; }
    let first = items.getOr(0, Item(0));
    return pool.getOr(id, 0) + first.value;
}
]=])
file(WRITE "${bound}/app/main.e" [=[
import tables;
import model;
import std.hash;
import std.memory;
func main() -> Int {
    let m = std.HashMap(String, std.HashSet(Int32))();
    let s = std.HashSet(Int)();
    s.add(7);
    m.put("ids", s);
    let pool = std.Arena(Int)();
    let id = pool.create(22);
    let items = std.Vector(model.Item)();
    items.push(model.Item(20));
    return tables.read(m, pool, id, items);
}
]=])
run("${bound}/app/main.e" 42 "")
execute_process(COMMAND "${ELITE}" --lib "${bound}/tables.e" -o "${bound}/client/tables.elp"
    COMMAND_ERROR_IS_FATAL ANY)
file(COPY "${bound}/app/main.e" DESTINATION "${bound}/client")
run("${bound}/client/main.e" 42 "")

# Even later declarations can override the standard key policy.
file(WRITE "${bound}/app/local.e" [=[
import std.hash;
func main() -> Int {
    let m = std.HashMap(Int, Int)();
    m.put(1, 42);
    return m.getOr(2, 0);
}
func hashKey(key: Int) -> Int { return 0; }
func keysEqual(a: Int, b: Int) -> Bool { return true; }
]=])
run("${bound}/app/local.e" 42 "")

# A caller's custom policy must not be accepted as the library's default.
file(WRITE "${bound}/defaults.e" [=[
import std.hash;
func count(s: std.HashSet(Int)) -> Int { return s.size(); }
]=])
file(WRITE "${bound}/app/conflict.e" [=[
import defaults;
import std.hash;
func hashKey(k: Int) -> Int { return 0; }
func keysEqual(a: Int, b: Int) -> Bool { return true; }
func main() -> Int { return defaults.count(std.HashSet(Int)()); }
]=])
execute_process(COMMAND "${ELITE}" --check "${bound}/app/conflict.e"
    RESULT_VARIABLE status ERROR_VARIABLE errors)
if(NOT status STREQUAL "1" OR NOT errors MATCHES "Argument type mismatch")
    message(FATAL_ERROR "Different hash policies must remain distinct. Got ${status} ${errors}")
endif()

# Template internals reuse the same container identities as the caller.
file(WRITE "${bound}/app/storage.e" [=[
import std.hash;
func total(v: std.Vector(Int), h: std.HashMap(String, Bool)) -> Int {
    return v.getOr(0, 0) + h.size();
}
func main() -> Int {
    let set = std.Set(Int)();
    set.add(41);
    let hash = std.HashSet(String)();
    hash.add("ok");
    return total(set.entries.handle.items, hash.entries);
}
]=])
run("${bound}/app/storage.e" 42 "")

# Nested anonymous constructors accept the same integer type arguments as annotations.
file(WRITE "${bound}/app/buffers.e" [=[
struct Buffer(T: Type, n: Int) { let data: [T; n]; }
func main() -> Int {
    let v = std.Vector(Buffer(Int, 2))();
    let b = Buffer(Int, 1 + 1)([0, 42]);
    v.push(b);
    let first = v.getOr(0, b);
    return first.data[1];
}
]=])
run("${bound}/app/buffers.e" 42 "")

run("${SOURCE}/examples/stdlib/threads.e" 42 "")
set(workers "import library.thread; import std.thread;
func square(x: Int) -> Int { return x * x; }")
file(WRITE "${root}/workers.e" "${workers}
func compute(early: Bool) -> Int {
    let w = thread square(6) else { return 0; };
    if (early) { return 6; }
    return join w;
}
func main() -> Int { return compute(true) + compute(false); }")
run("${root}/workers.e" 42 "")
set(start "let w = thread square(6) else { return 0; };")
reject("${workers} func main() -> Int { ${start} let a = join w; return join w; }"
    "No active worker")
reject("${workers} func main() -> Int {
    parallel { let a = square(1); let b = square(a); } return b;
}" "Unbound variable: a")
reject("${workers} func main() -> Int {
    let w = thread square(6) else {}; return join w;
}" "thread else must return")
reject("${workers} func indirect(x: Int) -> Int { return square(x); }
func main() -> Int { parallel { let a = indirect(1); } return a; }"
    "Worker must return arithmetic")

run("${SOURCE}/examples/stdlib/sync.e" 42 "")
file(WRITE "${root}/sync-unlock.e" [=[
import library.thread;
import std.thread;
import std.sync;

func hold(counter: Mutex) -> Int {
    let g = lock(counter);
    set(g, 7);
    return 1;
}

func main() -> Int {
    let counter = mutex(0);
    let worker = thread hold(counter) else { return 1; };
    let ignored = join worker;
    let i = 0;
    while (i < 2) {
        let g = lock(counter);
        set(g, i + 8);
        i += 1;
        if (i == 1) { continue; }
        break;
    }
    let g = lock(counter);
    if (get(g) != 9) { return 2; }
    return 42;
}
]=])
run("${root}/sync-unlock.e" 42 "")
file(WRITE "${root}/sync-trylock.e" [=[
import library.thread;
import std.thread;
import std.sync;
import std.atomic;

func hold(counter: Mutex, flag: AtomicInt) -> Int {
    let g = lock(counter);
    store(flag, 1);
    while (load(flag) != 2) { sleep(1); }
    return get(g);
}

func main() -> Int {
    let counter = mutex(1);
    let flag = atomic(0);
    let worker = thread hold(counter, flag) else { return 1; };
    while (load(flag) == 0) { sleep(1); }
    let busy = tryLock(counter);
    if (busy.ok) { return 3; }
    store(flag, 2);
    let ignored = join worker;
    let free = tryLock(counter);
    if (!free.ok) { return 5; }
    set(free, 42);
    return get(free);
}
]=])
run("${root}/sync-trylock.e" 42 "")
file(WRITE "${root}/sync-cond.e" [=[
import library.thread;
import std.thread;
import std.sync;

func waiter(counter: Mutex, ready: Cond) -> Int {
    let g = lock(counter);
    while (get(g) == 0) { wait(ready, g); }
    return get(g);
}

func main() -> Int {
    let counter = mutex(0);
    let ready = cond();
    let worker = thread waiter(counter, ready) else { return 1; };
    if (true) {
        let g = lock(counter);
        set(g, 42);
        notify(ready);
    }
    return join worker;
}
]=])
run("${root}/sync-cond.e" 42 "")
file(WRITE "${root}/sync-atomic-store.e" [=[
import library.thread;
import std.thread;
import std.atomic;

func publish(flag: AtomicInt) -> Int {
    store(flag, 42);
    return 0;
}

func main() -> Int {
    let flag = atomic(0);
    let worker = thread publish(flag) else { return 1; };
    let ignored = join worker;
    return load(flag);
}
]=])
run("${root}/sync-atomic-store.e" 42 "")
reject("import library.thread; import std.thread; import std.vector;
func leak(items: IntVector) -> Int { return size(items); }
func main() -> Int {
    let items = vector();
    let worker = thread leak(items) else { return 1; };
    return join worker;
}" "Expected a worker with shared handles")
reject("import library.thread; import std.thread;
func square(x: Int) -> Int { return x * x; }
func main() -> Int {
    let worker = thread square(6) else { return 1; };
    let value = join worker;
    return join worker;
}" "No active worker")
function(abortProgram program reason)
    file(WRITE "${root}/abort.e" "${program}")
    execute_process(COMMAND "${ELITE}" --run "${root}/abort.e"
        RESULT_VARIABLE status ERROR_VARIABLE errors)
    if(status STREQUAL "0" OR NOT errors MATCHES "${reason}")
        message(FATAL_ERROR "Expected abort ${reason}, got ${status} ${errors}")
    endif()
endfunction()
abortProgram("import std.sync;
func main() -> Int {
    let counter = mutex(0);
    let g = lock(counter);
    let h = lock(counter);
    return get(h);
}" "mutex already held by this thread")
abortProgram("import library.thread;
import std.thread;
import std.sync;
func square(x: Int) -> Int { return x * x; }
func main() -> Int {
    let counter = mutex(0);
    let g = lock(counter);
    let worker = thread square(1) else { return 1; };
    return join worker;
}" "join while holding a lock")
