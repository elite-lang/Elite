cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/../..")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap comptime")
file(MAKE_DIRECTORY "${work}")
set(grammar "${root}/src/Parser/Elite.e")

# Compare both compilers with a known result. A shared failure or a
# successful check that leaves the reflection call in IR cannot pass.
function(run entry expected)
    foreach(tool IN ITEMS ELITE DRIVER)
        execute_process(COMMAND "${${tool}}" --run "${entry}" WORKING_DIRECTORY "/"
            RESULT_VARIABLE status ERROR_VARIABLE error TIMEOUT 20)
        if(NOT status STREQUAL expected OR NOT error STREQUAL "")
            message(FATAL_ERROR "${entry} ${tool} returned ${status}, expected ${expected}: ${error}")
        endif()
    endforeach()
endfunction()

run("${root}/examples/stdlib/template_namespace.e" 42)
run("${root}/test/fixtures/stdlib/template_defaults.e" 42)
run("${root}/examples/stdlib/template_platform.e" 42)
run("${root}/test/fixtures/stdlib/template_control.e" 42)
run("${root}/test/fixtures/stdlib/template_fields.e" 42)
run("${root}/test/fixtures/stdlib/template_functions.e" 42)
set(templates "${root}/test/fixtures/comptime/templates")
foreach(example IN ITEMS closure loop decl tuple tupleloop empty tuplefn fnover forward)
    run("${templates}/${example}.e" 42)
endforeach()
foreach(tool IN ITEMS ELITE DRIVER)
    execute_process(COMMAND "${CMAKE_COMMAND}" -E env ELITE_TARGET_OS=Windows
        ELITE_TARGET_ARCH=X86 ELITE_TARGET_ABI=MSVC ELITE_TARGET_ENDIAN=Little
        ELITE_TARGET_POINTER_WIDTH=32 ELITE_BUILD_MODE=Debug ELITE_BUILD_FEATURES=other,trace
        "${${tool}}" --run "${templates}/settings.e"
        RESULT_VARIABLE status ERROR_VARIABLE error TIMEOUT 20)
    if(NOT status STREQUAL "42" OR NOT error STREQUAL "")
        message(FATAL_ERROR "${tool} target selection returned ${status}: ${error}")
    endif()
endforeach()
file(MAKE_DIRECTORY "${work}/conditional")
file(WRITE "${work}/conditional/helper.e" "func answer() -> Int { return 42; }")
file(WRITE "${work}/conditional/main.e" [=[
@comptime if (true) { import helper; } else { import unavailable; }
func main() -> Int { return answer(); }
]=])
run("${work}/conditional/main.e" 42)
# The caller and an imported module both define twice. The function value
# must keep its qualifier when substituted into a template from another file.
file(MAKE_DIRECTORY "${work}/template_imports")
file(WRITE "${work}/template_imports/operations.e" "func twice(x: Int) -> Int { return x * 2; }")
file(WRITE "${work}/template_imports/transform.e" [=[
template Apply(f: Fn(Int, Int)) { func Self(x: Int) -> Int { return f(x); } }
]=])
file(WRITE "${work}/template_imports/main.e" [=[
import operations;
import transform;
func twice(x: Int) -> Int { return 0; }
specialize Double = Apply(operations.twice);
func main() -> Int { return Double(21); }
]=])
run("${work}/template_imports/main.e" 42)
set(packet "${root}/test/fixtures/reflection/packet.e")
run("${packet}" 20)
execute_process(COMMAND "${DRIVER}" --types "${grammar}" "${packet}"
    OUTPUT_VARIABLE types COMMAND_ERROR_IS_FATAL ANY)
if(NOT types MATCHES "readSequence: UInt32" OR NOT types MATCHES "buffer: \\[UInt8;20\\]")
    message(FATAL_ERROR "Missing reflected field type or array extent: ${types}")
endif()
foreach(example IN ITEMS main records/main columns/main projection/main types/main)
    run("${root}/examples/comptime/${example}.e" 42)
endforeach()

set(path "${work}/main.e")
file(WRITE "${path}" [=[
struct Pair { let b: UInt8; let n: Int; }
func choose(T: Type, i: Int) -> Type {
    if (i < 0) { return Bool; }
    let fs = fields(T);
    return fs[i].type;
}
let Item = choose(Pair, 1);
let width = sizeOf(Item);
func main() -> Int {
    let f = fields(Pair)[1];
    if (sameType(choose(Pair, -1), Bool) && f.name == "n" && f.writable) {
        return width + alignOf(Pair) + f.offset + bitWidth(Item);
    }
    return 0;
}
]=])
run("${path}" 44)

# A local type binding is visible to both annotations and constructors.
file(WRITE "${path}" [=[
func main() -> Int {
    let A = arrayOf(Int, 2);
    let a: A = [20, 22];
    let Pair = recordOf("l", Int, "r", Int);
    let pair = Pair(a[0], a[1]);
    return pair.l + pair.r;
}
]=])
run("${path}" 42)

file(WRITE "${path}" [=[
func sum(n: Int) -> Int {
    if (n <= 0) { return 0; }
    return n + sum(n-1);
}
func main() -> Int { return eval(sum(9)); }
]=])
run("${path}" 45)
execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${path}"
    OUTPUT_VARIABLE ir COMMAND_ERROR_IS_FATAL ANY)
if(NOT ir MATCHES "ret i32 45" OR ir MATCHES "call i32 @f[0-9]+\\(i32")
    message(FATAL_ERROR "Expected a folded recursive result: ${ir}")
endif()

# A generated record uses the extent from its own iteration.
file(WRITE "${path}" [=[
func Row(T: Type) -> Type {
    let R = T;
    let n = 0;
    do {
        n++;
        struct Data { let values: [T; n]; }
        R = Data;
    } until (n == 2);
    return R;
}
let Pair = Row(Int);
func main() -> Int { let p = Pair([1, 42]); return p.values[1]; }
]=])
run("${path}" 42)

# A file-level constant can receive a type from an array parameter.
file(WRITE "${path}" [=[
func last(types: [Type; 2]) -> Type { return types[types.length - 1]; }
const Answer = last([Bool, Int]);
func main() -> Int { let n: Answer = 42; return n; }
]=])
run("${path}" 42)

# Reflection-only records should never demand a runtime layout for Field.
file(WRITE "${path}" [=[
struct Packet { let value: Int; }
struct Descriptor { let f: Field; }
func describe(f: Field) -> Descriptor { return Descriptor(f); }
const Payload: Type = describe(fields(Packet)[0]).f.type;
func main() -> Int { let value: Payload = 42; return value; }
]=])
run("${path}" 42)

# Equal evaluated arguments share one type. Distinct scalar arguments
# must not alias, even when both records have the same field layout.
file(WRITE "${path}" [=[
struct Tag(T: Type, n: Int, name: String) { let value: T; }
let A = Tag(Int, 1 + 1, "a:b");
func main() -> Int {
    if (!sameType(A, Tag(Int, 2, "a:b"))) { return 1; }
    if (sameType(A, Tag(Int, 2, "a"))) { return 2; }
    if (sameType(A, Tag(Int, 3, "a:b"))) { return 3; }
    return 42;
}
]=])
run("${path}" 42)

# The static operand is supplied by the forwarding caller. The other
# operand stays dynamic and is evaluated exactly once.
file(WRITE "${path}" [=[
func scale(x: Int, step: Int) -> Int { return x * $(literal(step)); }
func forward(x: Int, n: Int) -> Int { return scale(x, n+1); }
func main() -> Int {
    let i = 9;
    let x = forward(i++, 3);
    return x + scale(i-7, 2);
}
]=])
run("${path}" 42)

# Repeated references to a mutable local cannot satisfy the same demand.
file(WRITE "${path}" [=[
func lift(x: Int) -> Int { return $(literal(x)); }
func outer(n: Int) -> Int { return lift(n + 1); }
func main() -> Int { let n = 40; n++; return outer(n); }
]=])
foreach(tool IN ITEMS ELITE DRIVER)
    execute_process(COMMAND "${${tool}}" --run "${path}" RESULT_VARIABLE status ERROR_VARIABLE error TIMEOUT 20)
    if(NOT status STREQUAL "1" OR NOT error MATCHES "cannot access runtime storage")
        message(FATAL_ERROR "Expected rejected runtime demand from ${tool}: ${status}, ${error}")
    endif()
endforeach()

# Nested index writes copy only the selected row in the evaluator.
file(WRITE "${path}" [=[
func modify(i: Int) -> Int {
    let rows: [[Int; 2]; 2] = [[1, 2], [3, 4]];
    let copy = rows;
    copy[i][0] = 39;
    return copy[i][0] + rows[i][0];
}
func main() -> Int { return eval(modify(1)); }
]=])
run("${path}" 42)

# An alias, a signature and a direct constructor must agree on the same
# nominal type. Carry the literal field default through synthetic layouts.
file(WRITE "${path}" [=[
@comptime func Box(T: Type) -> Type {
    struct Data { let n: T; let extra: Int = 2; }
    return Data;
}
let I = Box(Int);
func sum(b: Box(Int)) -> Int { return b.n + b.extra; }
func main() -> Int { let b: I = Box(Int)(40); return sum(b); }
]=])
run("${path}" 42)

# Forward overloads, string ranges, nested eval and mutable conditionals.
file(WRITE "${path}" [=[
const seed = eval(value("elite"[1:4]));
func value(s: String) -> Int { return len(s) * 10; }
func value(n: Int) -> Int { return n + 1; }
func update(n: Int) -> Int {
    let x = n;
    return if (x > 0) { ++x } else { x += 3 };
}
func main() -> Int { return seed + eval(update(9)) + eval(update(-1)); }
]=])
run("${path}" 42)

# A folded rectangular record uses the same row-major coordinates as runtime.
file(WRITE "${path}" [=[
struct Grid { let t: Type; let values: [Int; 2, 2]; }
func edit(g: Grid) -> Grid {
    let q = g;
    q.values[1, 1] = q.values[1, 0] + 1;
    return q;
}
func main() -> Int {
    let g = Grid(Int, [[0, 1], [40, 1]]);
    let q = edit(g);
    let i = 1;
    return q.values[i, i] + g.values[3];
}
]=])
run("${path}" 42)

# Evaluate array bounds and intermediate arithmetic at their source widths.
file(WRITE "${path}" [=[
func main() -> Int {
    let values: [Int; eval(sizeOf(Int32) - 2)] = [42, 0];
    const hi = UInt64(0) - UInt64(1);
    if (eval(hi / UInt64(2) == (hi >> UInt64(1))) &&
        eval(Float32(16777216) + Float32(1) == Float32(16777216))) {
        return values[0];
    }
    return 0;
}
]=])
run("${path}" 42)

# One static argument fixes the layout while the second remains dynamic.
file(WRITE "${path}" [=[
func Buf(n: Int) -> Type {
    struct Data { let a: [Int32; n]; }
    return Data;
}
func f(@comptime n: Int, x: Int) -> Int {
    let B = Buf(n);
    return sizeOf(B) + x;
}
func main() -> Int { return f(2, 34); }
]=])
run("${path}" 42)

# Do not silently wrap a column into the next row, or evaluate a zero divisor.
function(reject_comptime source pattern)
    file(WRITE "${path}" "${source}")
    foreach(tool IN ITEMS ELITE DRIVER)
        execute_process(COMMAND "${${tool}}" --run "${path}" RESULT_VARIABLE status ERROR_VARIABLE error TIMEOUT 20)
        if(NOT status STREQUAL "1" OR NOT error MATCHES "${pattern}")
            message(FATAL_ERROR "Expected ${pattern} from ${tool}: ${status}, ${error}")
        endif()
    endforeach()
endfunction()
reject_comptime([=[
func bad(xs: [Int; 2]) -> Int { @comptime for (i in xs) { return i; } return 0; }
func main() -> Int { return bad([42, 43]); }
]=] "Runtime binding|compile-time array")
reject_comptime([=[
template Options(config: Tuple(Int, Bool)) { func Self() -> Int { return 42; } }
specialize Bad = Options(Tuple(42, 1));
func main() -> Int { return Bad(); }
]=] "Expected Bool|compile-time Tuple")
reject_comptime([=[
template Apply(f: Fn(Int, Int)) { func Self(n: Int) -> Int { return f(n); } }
func bad(x: Int) -> Int { return Apply((y: Int) => x + y)(40); }
func main() -> Int { return bad(2); }
]=] "Runtime binding")
reject_comptime([=[
func check(flag: Bool) -> Int {
    @comptime if (flag) { return 1; } else { return 0; }
}
func main() -> Int { return check(true); }
]=] "@comptime|compile-time Bool")
reject_comptime([=[
func wrong(x: Bool) -> Bool { return x; }
template Apply(f: Fn(Int, Int)) { func Self(x: Int) -> Int { return f(x); } }
specialize Bad = Apply(wrong);
func main() -> Int { return 0; }
]=] "Expected Fn|matching function")
reject_comptime([=[
@comptime match 3 { 2 => { func main() -> Int { return 0; } } }
]=] "No matching compile-time arm")

reject_comptime([=[
struct Grid { let vals: [Int; 2, 2]; }
func main() -> Int {
    let g = Grid([[0, 1], [2, 3]]);
    g.vals[0, 2] = 42;
    return g.vals[1, 0];
}
]=] "Array index out of bounds")
reject_comptime([=[
func main() -> Int {
    if (eval(UInt64(1) / UInt64(0) == UInt64(1))) { return 1; }
    return 0;
}
]=] "division by zero")

# A returned domain must retain its operands after the generator exits.
run("${root}/examples/comptime/domains/main.e" 42)
file(WRITE "${path}" [=[
@comptime func extend(T: Type) -> Type {
    let S: Type = T;
    S = S | Bool;
    return S;
}
func main() -> Int {
    let SmallInteger = Integer & (Int8 | Int16);
    let Other = ~SmallInteger;
    if (containsType(extend(Int), Bool) && containsType(Other, Int32) &&
        !containsType(Other, Int8) && containsType(Signed, Int16) &&
        !containsType(Unsigned, Int16) && containsType(Floating, Float64)) {
        return 42;
    }
    return 1;
}
]=])
run("${path}" 42)
reject_comptime("func main() -> Int { return bitWidth(Int | Bool); }" "Expected a .*Type")

# Stored domains are shared by reflection and overload filtering.
run("${root}/examples/inference/computed/main.e" 42)
file(WRITE "${path}" [=[
struct Left { let n: Int; }
struct Right { let n: Int; }
let Both = Left | Right;
func main() -> Int {
    if (!isEmptyType(Both) && isEmptyType(Both & ~Both) &&
        isSubsetType(Left, Both) && !isSubsetType(Left, Right) &&
        isSubsetType(Any, Both | ~Both) && !isSubsetType(Any, Numeric)) { return 42; }
    return 1;
}
]=])
run("${path}" 42)

run("${root}/examples/inference/factories/main.e" 42)
file(WRITE "${path}" [=[
func choose(x: T, y: U) -> Int where T in Integer, U in Integer && bitWidth(T) < bitWidth(U) {
    return 40;
}
func choose(x: T, y: U) -> Int where T in Any, U in Any { return 2; }
func main() -> Int {
    let x: Int8 = 1;
    let y: Int16 = 2;
    return choose(x,y) + choose(y,x);
}
]=])
run("${path}" 42)
reject_comptime([=[
func keep(x: T) -> T where T in Integer && bitWidth(T) { return x; }
func main() -> Int { return keep(42); }
]=] "Expected compile-time Bool")
reject_comptime([=[
@comptime func makeKeep(S: Type, bits: Int) -> Function {
    func keep(x: T) -> T where T in S && bitWidth(T) >= bits { return x; }
    return keep;
}
let keepWide = makeKeep(Integer, 32);
func main() -> Int { let x: Int8 = 1; return Int(keepWide(x)); }
]=] "No matching overload")

# Specialization must be independent of declaration order.
foreach(order IN ITEMS "Numeric;Integer;Int32" "Int32;Numeric;Integer" "Integer;Int32;Numeric")
    file(WRITE "${path}" "")
    foreach(domain IN LISTS order)
        set(answer 1)
        if(domain STREQUAL "Int32")
            set(answer 42)
        endif()
        file(APPEND "${path}" "func f(x: T) -> Int where T in ${domain} { return ${answer}; }\n")
    endforeach()
    file(APPEND "${path}" "func main() -> Int { return f(1); }")
    run("${path}" 42)
endforeach()
file(WRITE "${path}" [=[
func keep(x: T) -> Int where T in (Integer & Integer) - Unsigned { return 42; }
func main() -> Int { return keep(1); }
]=])
run("${path}" 42)
file(WRITE "${path}" [=[
@comptime func word(T: Type) -> Bool { return bitWidth(T) == 32; }
func keep(x: T) -> T where T in Integer && word(T) { return x; }
func main() -> Int { return keep(42); }
]=])
run("${path}" 42)

# Imported generics retain the domain of their defining module.
file(MAKE_DIRECTORY "${work}/lexical/api" "${work}/lexical/app")
file(WRITE "${work}/lexical/api/domains.e" [=[
let Allowed = Integer & (Int8 | Int16);
func accept(x: T) -> Int where T in Allowed { return 42; }
]=])
file(WRITE "${work}/lexical/app/demo.e" [=[
import api;
let Allowed = Floating;
func main() -> Int { let x: Int8 = 2; return api.accept(x); }
]=])
run("${work}/lexical/app/demo.e" 42)

# Captures are attached to the generated declaration, including its body.
file(WRITE "${path}" [=[
@comptime func factory(S: Type, bits: Int) -> Function {
    func pick(x: T) -> Int where T in S && bitWidth(T) >= bits { return bits; }
    return pick;
}
let a = factory(Integer, 10);
let b = factory(Integer, 32);
func main() -> Int { return a(1) + b(1); }
]=])
run("${path}" 42)
reject_comptime([=[
func bad(x: T, bits: Int) -> T where T in Integer && bitWidth(T) >= bits { return x; }
func main() -> Int { return bad(42, 32); }
]=] "Unbound variable: bits|cannot access runtime storage")

# Omitted compile-time parameters use the same evidence as explicit ones.
set(pair [=[
@comptime func count(T: Type, N: Int, xs: [T; N], ys: [T; N]) -> Int { return N; }
]=])
file(WRITE "${path}" "${pair}func main() -> Int { return count([1,2],[3,4]) + count(Int,3,[1,2,3],[4,5,6]); }")
run("${path}" 5)
reject_comptime("${pair}func main() -> Int { return count([1,2],[3]); }" "Conflicting lengths for N")
reject_comptime("${pair}func main() -> Int { return count([1,2],[true,false]); }" "Conflicting types for T")
file(WRITE "${path}" [=[
@comptime func bytes(T: Type, x: T) -> Int { return sizeOf(T); }
func main() -> Int { return bytes(42); }
]=])
run("${path}" 4)

# Forwarded arguments are bound before a dependent call is evaluated.
file(WRITE "${path}" [=[
@comptime func outer(x: Int) -> Int { return inner(x); }
@comptime func inner(x: Int) -> Int { return bytes(x); }
@comptime func bytes(T: Type, x: T) -> Int { return sizeOf(T); }
@comptime func size(xs: [Int; 3]) -> Int { return count(xs); }
@comptime func count(T: Type, N: Int, xs: [T; N]) -> Int { return N; }
func main() -> Int { return outer(42) + size([1,2,3]); }
]=])
run("${path}" 7)
reject_comptime([=[
@comptime func bytes(T: Type, x: T) -> Int { return sizeOf(T); }
func runtime(x: Int) -> Int { return bytes(x); }
func main() -> Int { return runtime(42); }
]=] "cannot access runtime storage")

# A dependent call can appear in an initializer, branch or arithmetic operand.
file(WRITE "${path}" [=[
@comptime func outer(x: Int) -> Int {
    let y = x + 1;
    let width = bytes(y);
    if (x > 0) { return width + y; }
    return bytes(x) + x;
}
@comptime func bytes(T: Type, x: T) -> Int { return sizeOf(T); }
func main() -> Int { return outer(33) + outer(0); }
]=])
run("${path}" 42)

# Prefer fixed arrays over bare T independently of declaration order.
set(scalar [=[
@comptime func bytes(T: Type, x: T) -> Int { return sizeOf(T); }
]=])
set(array [=[
@comptime func bytes(T: Type, N: Int, x: [T; N]) -> Int { return N; }
]=])
set(calls "func main() -> Int { return bytes(7) + bytes([1,2,3]) + bytes(Int,2,[1,2]); }")
file(WRITE "${path}" "${scalar}${array}${calls}")
run("${path}" 9)
file(WRITE "${path}" "${array}${scalar}${calls}")
run("${path}" 9)
set(shapes [=[
@comptime func pick(T: Type, N: Int, xs: [T; N], ys: [T; N]) -> Int { return N; }
@comptime func pick(T: Type, A: Int, B: Int, xs: [T; A], ys: [T; B]) -> Int { return B; }
]=])
file(WRITE "${path}" "${shapes}func main() -> Int { return pick([1,2],[3,4,5]); }")
run("${path}" 3)
reject_comptime("${shapes}func main() -> Int { return pick([1,2],[3,4]); }" "Ambiguous overload: pick")
reject_comptime("${shapes}func main() -> Int { return pick([1,2],[true]); }" "No matching overload: pick")

# The where binder supplies T to both overload resolution and evaluation.
set(narrow [=[
@comptime func pick(x: T) -> Int where T in Int { return 21; }
]=])
set(wide [=[
@comptime func pick(x: T) -> Int where T in Integer { return 7; }
]=])
set(usePick "func main() -> Int { return pick(3) + pick(Int, 5); }")
file(WRITE "${path}" "${wide}${narrow}${usePick}")
run("${path}" 42)
file(WRITE "${path}" "${narrow}${wide}${usePick}")
run("${path}" 42)
reject_comptime("${wide}${narrow}func main() -> Int { return pick(true); }" "No matching overload: pick")
file(WRITE "${path}" [=[
@comptime func size(N: Int, xs: [T; N]) -> Int where T in Integer { return N; }
@comptime func word(x: T) -> Int where T in Integer && bitWidth(T) == 32 { return 39; }
func main() -> Int { return word(1) + size([1,2,3]); }
]=])
run("${path}" 42)
reject_comptime([=[
@comptime func word(x: T) -> Int where T in Integer && bitWidth(T) == 64 { return 39; }
func main() -> Int { return word(1); }
]=] "No matching overload: word")

# The type used for where must be the one bound during execution.
reject_comptime([=[
@comptime func word(x: T) -> Int where T in Int { return sizeOf(T); }
func main() -> Int { return word(Int8, 1); }
]=] "No matching overload: word")
reject_comptime([=[
@comptime func size(N: Int, xs: [T; N]) -> Int where T in Integer { return N; }
func main() -> Int { return size(Int, 2, [1,2,3]); }
]=] "No matching overload: size")

# Explicit extents select between the two different axis assignments.
set(axes [=[
@comptime func axis(T: Type, N: Int, M: Int, x: [T; N], y: [T; M]) -> Int { return 40; }
@comptime func axis(T: Type, N: Int, M: Int, x: [T; M], y: [T; N]) -> Int { return 2; }
]=])
file(WRITE "${path}" "${axes}func main() -> Int { return axis(Int,2,3,[1,2],[3,4,5]) + axis(Int,3,2,[1,2],[3,4,5]); }")
run("${path}" 42)
reject_comptime("${axes}func main() -> Int { return axis([1,2],[3,4,5]); }" "Ambiguous overload: axis")

# The loop and the short circuit run before the result type has a target layout.
file(WRITE "${path}" [=[
func choose(T: Type, n: Int) -> Type {
    let x = 0;
    for (let i = 0; i < n; i++) {
        if (i == 1) { continue; }
        if (i == 4) { break; }
        x = x + i;
    }
    if (x == 5 || 1 / 0 == 0) { return T; }
    return Bool;
}
let Answer = choose(Int, 7);
func main() -> Int { let x: Answer = 42; return x; }
]=])
run("${path}" 42)
