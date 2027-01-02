set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap-typed-ir")
file(MAKE_DIRECTORY "${work}")

function(check_program name expected source)
    set(path "${work}/${name}")
    file(WRITE "${path}.e" "${source}")
    execute_process(COMMAND "${GEN}" "${path}.e" OUTPUT_FILE "${path}.ll" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${LLC}" -filetype=obj -relocation-model=pic "${path}.ll" -o "${path}.o"
        COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${CC}" "${path}.o" -o "${path}" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${path}" RESULT_VARIABLE native)
    execute_process(COMMAND "${JIT}" "${path}.ll" RESULT_VARIABLE jit)
    execute_process(COMMAND "${ELITE}" --run "${path}.e" RESULT_VARIABLE reference)
    foreach(mode native jit reference)
        if(NOT "${${mode}}" STREQUAL "${expected}")
            message(FATAL_ERROR "${name} ${mode} returned ${${mode}}, expected ${expected}")
        endif()
    endforeach()
endfunction()

check_program(nested 42 [=[
func main() -> Int { return pick(3) + pick(9) + pick(1); }
func pick(x: Int) -> Int {
    return if (x < 4) { if (x == 3) { x * 5 } else { x + 2 } } else { x * 3 - 3 };
}
]=])
check_program(signed 17 [=[
func negative() -> Int { return 2 - 9; }
func main() -> Int { return if (negative() < 0) { 17 } else { 4 }; }
]=])

function(reject name diagnostic source)
    set(path "${work}/${name}.e")
    file(WRITE "${path}" "${source}")
    execute_process(COMMAND "${ELITE}" --check "${path}" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${GEN}" "${path}" RESULT_VARIABLE status OUTPUT_VARIABLE out ERROR_VARIABLE error)
    if(NOT "${status}" STREQUAL "1" OR NOT "${out}" STREQUAL "" OR NOT error MATCHES "${diagnostic}")
        message(FATAL_ERROR "${name} did not fail cleanly (${status}): ${error} ${out}")
    endif()
endfunction()

reject(signature "Unsupported function signature" [=[
func unsupported(x: Float) -> Float { return x; }
func main() -> Int { return 1; }
]=])
reject(operation "Unsupported function body" [=[
func half(x: Int) -> Int { return x / 2; }
func main() -> Int { return half(84); }
]=])

# Each iteration exits by exactly one edge, including continue and break.
check_program(cleanup_edges 9 [=[
func main() -> Int {
    let x = 0;
    for (let i = 0; i < 5; i++) {
        defer x = x + 1;
        if (i == 2) { continue; }
        if (i == 4) { break; }
        x = x + i;
    }
    return x;
}
]=])

check_program(cleanup_order 21 [=[
func main() -> Int {
    let x = 0;
    if (x == 0) {
        defer x = x * 10 + 1;
        defer x = x * 10 + 2;
    }
    defer x = 99;
    return x;
}
]=])

check_program(nested_loops 12 [=[
func main() -> Int {
    let x = 0;
    let outer = 0;
    while (outer < 3) {
        outer++;
        let inner = 0;
        while (inner < 8) {
            inner++;
            if (inner == 2) { continue; }
            if (inner == 4) { break; }
            x = x + inner;
        }
    }
    return x;
}
]=])

check_program(post_test 7 [=[
func main() -> Int {
    let i = 0;
    do { i++; } while (i < 3);
    do { i++; } until (i >= 7);
    return i;
}
]=])

check_program(returns 42 [=[
func pick(n: Int) -> Int {
    let x = n;
    if (x > 0) { return x--; } else { return 7; }
}
func main() -> Int { return pick(35) + pick(0); }
]=])

check_program(no_fallthrough 42 [=[
func first() -> Int { do { return 20; } while (false); }
func main() -> Int { while (true) { return first() + 22; } }
]=])

check_program(shadow 7 [=[
func main() -> Int {
    let x = 7;
    if (x == 7) { let x = 1; x++; }
    return x;
}
]=])

reject(cleanup "Unsupported function body" [=[
func main() -> Int {
    let x = 2;
    defer x = 84 / x;
    return x;
}
]=])

check_program(arguments 123 [=[
func main() -> Int {
    let x = 1;
    return digits(x++, identity(x++), x++);
}
func identity(n: Int) -> Int { return n; }
func digits(a: Int, b: Int, c: Int) -> Int { return a * 100 + b * 10 + c; }
]=])

check_program(recursive 55 [=[
func sum(n: Int, acc: Int) -> Int {
    if (n == 0) { return acc; }
    return sum(n - 1, acc + n);
}
func main() -> Int { return sum(10, 0); }
]=])

check_program(wide 36 [=[
func total(a: Int, b: Int, c: Int, d: Int, e: Int, f: Int, g: Int, h: Int) -> Int {
    return a + b + c + d + e + f + g + h;
}
func main() -> Int { return total(1, 2, 3, 4, 5, 6, 7, 8); }
]=])

check_program(logical 42 [=[
func gate(ok: Bool, n: Int, flip: Bool) -> Bool {
    return if (flip) { !ok } else { ok && n == 2 };
}
func main() -> Int {
    let i = 0;
    let skip = i == 1 && i++ == 0;
    let ok = !skip || i++ == 0;
    ok = (ok && i++ == 0) && (skip || i++ == 1);
    if (gate(ok, i, false) && gate(skip, i, true)) { return 40 + i; }
    return 0;
}
]=])
file(READ "${work}/logical.ll" logical)
foreach(pattern "define zeroext i1 @gate(i1 zeroext" "call zeroext i1 @gate(i1 zeroext")
    string(FIND "${logical}" "${pattern}" index)
    if(index EQUAL -1)
        message(FATAL_ERROR "Missing Boolean ABI attribute in ${pattern}")
    endif()
endforeach()

reject(argument "Unsupported function body" [=[
func sum(x: Int, y: Int) -> Int { return x + y; }
func main() -> Int { return sum(10, 64 / 2); }
]=])

# Link a C caller against the generated code so that caller and callee do
# not share the same lowering implementation. The executable owns main.
file(WRITE "${work}/caller.c" [=[
#include <stdbool.h>
#include <stdint.h>
extern bool gate(bool ok, int32_t n, bool flip);
int main(void) {
    for (int ok = 0; ok <= 1; ++ok)
        for (int n = 1; n <= 3; ++n)
            for (int flip = 0; flip <= 1; ++flip)
                if (gate(ok, n, flip) != (flip ? !ok : ok && n == 2)) return 1;
    return 0;
}
]=])
execute_process(COMMAND "${CC}" -shared logical.o -o libgate.so
    WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CC}" -std=c11 -Werror caller.c -L. -lgate "-Wl,-rpath,$ORIGIN" -o caller
    WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/caller" COMMAND_ERROR_IS_FATAL ANY)

check_program(records 42 [=[
struct Pair { let x: Int; let y: Int; }
struct Box { let active: Bool; let pair: Pair; let bias: Int; }
func update(b: Box, n: Int) -> Box {
    let copy = b;
    copy.pair.x++;
    copy.pair.y = copy.pair.y + n;
    copy.active = !copy.active;
    return copy;
}
func main() -> Int {
    let original = Box(false, Pair(1, 2), 5);
    let next = update(original, 30);
    if (original.active || !next.active) { return 0; }
    return original.pair.x + original.pair.y + next.pair.x + next.pair.y + next.bias;
}
]=])

check_program(record_choice 42 [=[
struct Pair { let x: Int; let y: Int; }
func choose(flag: Bool, p: Pair, q: Pair) -> Pair {
    return if (flag) { p } else { q };
}
func main() -> Int {
    let x = 20;
    let p = Pair(x++, x++);
    return choose(false, p, Pair(p.y, x)).x + p.y;
}
]=])

check_program(pointer_callback 42 [=[
struct Pair { let x: Int; let y: Int; }
struct Task { let pair: *Pair; let run: CFn(*Int, Int); }
func bump(p: *Int) -> Int { *p = *p + 1; return *p; }
func apply(t: Task) -> Int {
    let f = t.run;
    if (f == null) { return 0; }
    return f(&t.pair.x) + t.pair.y;
}
func main() -> Int {
    let p = Pair(19, 22);
    let t = Task(&p, bump);
    return apply(t);
}
]=])
check_program(readonly_pointer 42 [=[
struct Pair { let x: Int; let y: Int; }
const base = Pair(20, 21);
func read(p: *const Int) -> Int { return *p; }
func readPair(p: *const Pair) -> Int { return p.x + p.y; }
func main() -> Int {
    let value = base;
    const offset = 1;
    let fixed: const Int = offset;
    let pointer: *const Pair = &value;
    return read(&value.x) + read(&fixed) + readPair(pointer) - base.x;
}
]=])
foreach(case IN ITEMS const_local const_pointee)
    if(case STREQUAL "const_local")
        set(source "func main() -> Int { let x: const Int = 1; x = 2; return x; }")
    else()
        set(source "func main() -> Int { let x = 1; let p: *const Int = &x; *p = 2; return x; }")
    endif()
    set(path "${work}/${case}.e")
    file(WRITE "${path}" "${source}\n")
    execute_process(COMMAND "${ELITE}" --check "${path}" RESULT_VARIABLE reference ERROR_VARIABLE reference_error)
    execute_process(COMMAND "${GEN}" "${path}" RESULT_VARIABLE generated
        OUTPUT_VARIABLE generated_output ERROR_VARIABLE generated_error)
    if(NOT "${reference}" STREQUAL "1" OR NOT "${generated}" STREQUAL "1" OR
       NOT "${generated_output}" STREQUAL "" OR NOT reference_error MATCHES "Invalid assignment" OR
       NOT generated_error MATCHES "Invalid assignment")
        message(FATAL_ERROR "${case}: const mutation was not rejected by both compilers")
    endif()
endforeach()
file(READ "${work}/pointer_callback.ll" callback_ir)
if(NOT callback_ir MATCHES "call i32 %" OR NOT callback_ir MATCHES "call void @llvm.trap")
    message(FATAL_ERROR "Expected a guarded indirect call")
endif()

check_program(pointer_cursor 42 [=[
struct Pair { let x: Int; let y: Int; }
struct Cursor { let pos: *Pair; }
func locate(c: *Cursor, count: *Int) -> *Cursor {
    *count = *count + 1;
    return c;
}
func main() -> Int {
    let p = Pair(20, 22);
    let start = &p;
    let c = Cursor(start);
    let calls = 0;
    let after = (locate(&c, &calls).pos += 1);
    if (calls != 1 || after != c.pos || Int(start - after) != 0 - 1) { return 1; }
    let end = c.pos--;
    if (end != after || c.pos != start) { return 2; }
    let old = c.pos++;
    let reset = (c.pos -= Int64(1));
    if (old != start || reset != start || c.pos != start) { return 3; }
    let q = 1 + start;
    let back = q - 1;
    return back.x + (q + (0 - 1)).y;
}
]=])
check_program(heap_pointer 42 [=[
struct Box { let value: Int; let next: *Box; }
func make(n: Int) -> *Box { return new Box(n, null); }
func main() -> Int {
    let p = make(20);
    defer delete p;
    let q = new Int(22);
    defer delete q;
    p.value = p.value + *q;
    return p.value;
}
]=])
file(READ "${work}/heap_pointer.ll" heap_ir)
if(NOT heap_ir MATCHES "call ptr @calloc" OR NOT heap_ir MATCHES "call void @free")
    message(FATAL_ERROR "Expected heap allocation and release calls")
endif()
check_program(heap_array 42 [=[
func main() -> Int {
    let n = 2;
    let values = new Int[n++];
    defer delete[] values;
    values[0] = 20;
    values[1] = 22;
    let p = &values[0];
    let q = p + 1;
    if (q - p != 1 || *q != 22) { return 1; }
    return values[0] + values[1] + n - 3;
}
]=])
check_program(heap_zero 42 [=[
func main() -> Int {
    let empty = new Int[0];
    defer delete[] empty;
    let values = new Int[2];
    defer delete[] values;
    values[1] = 42;
    return values[0] + values[1];
}
]=])
file(READ "${work}/heap_array.ll" array_ir)
if(NOT array_ir MATCHES "validLength" OR NOT array_ir MATCHES "inBounds" OR
   NOT array_ir MATCHES "call void @llvm.trap")
    message(FATAL_ERROR "Expected heap length and index guards")
endif()
reject(heap_matrix "Unsupported function body" [=[
func main() -> Int { let values = new Int[2, 3]; defer delete[] values; return values[0, 0]; }
]=])
file(READ "${work}/pointer_cursor.ll" cursor_ir)
if(NOT cursor_ir MATCHES "getelementptr %Pair," OR cursor_ir MATCHES "getelementptr inbounds %Pair, ptr [^,]+, i64 ")
    message(FATAL_ERROR "Pointer offsets require non-inbounds element GEPs")
endif()

reject(unsupported_stride "Unsupported function body" [=[
func shift(p: *Float) -> *Float { return p + 1; }
func main() -> Int { return 0; }
]=])

reject(closure_signature "Unsupported function signature" [=[
func invoke(f: Fn(Int, Int)) -> Int { return f(1); }
func main() -> Int { return 0; }
]=])

reject(layout "Unsupported record layout" [=[
struct Bad { let n: Float; }
func main() -> Int { return 0; }
]=])

if(ARCH MATCHES "^(x86_64|amd64|AMD64)$")
    check_program(large_callback 42 [=[
struct Big { let x: Int; let y: Int; let z: Int; let w: Int; let n: Int; }
@c func change(b: Big, flag: Bool) -> Big {
    let c = b;
    if (flag) { c.n = c.n + c.x; }
    return c;
}
func invoke(f: CFn(Big, Bool, Big), b: Big) -> Big { return f(b, true); }
func main() -> Int { return invoke(change, Big(2, 0, 0, 0, 40)).n; }
]=])
    check_program(record_abi 42 [=[
struct Flag { let ready: Bool; let value: Int; }
struct Pair { let x: Int; let y: Int; }
struct Bits { let x: Bool; let y: Bool; let z: Bool; }
@c func change(p: Bits) -> Bits { return Bits(p.z, !p.y, p.x); }
@c func toggle(p: Flag, n: Int) -> Flag { return Flag(!p.ready, p.value + n); }
@c func step(p: *Pair, n: Int, action: CFn(*Pair, Int)) -> Int {
    let q = p + n;
    return action(q) + Int(q - p);
}
@c func transform(f: CFn(Pair, *Int, Pair), p: Pair, n: *Int) -> Pair {
    if (f == null || n == null) { return p; }
    return f(p, n);
}
@c func swap(p: Pair) -> Pair { return Pair(p.y, p.x); }
func main() -> Int {
    let f = toggle(Flag(false, 37), 3);
    let bits = change(Bits(true, false, false));
    if (!f.ready || bits.x || !bits.y || !bits.z) { return 0; }
    return f.value + swap(Pair(1, 2)).x;
}
]=])
    file(WRITE "${work}/record_caller.c" [=[
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
typedef struct { bool ready; int32_t value; } Flag;
typedef struct { int32_t x, y; } Pair;
_Static_assert(offsetof(Flag, value) == 4 && sizeof(Flag) == 8, "unexpected layout");
typedef struct { bool x, y, z; } Bits;
extern Bits change(Bits);
extern Flag toggle(Flag, int32_t);
extern Pair swap(Pair);
extern int32_t step(Pair *, int32_t, int32_t (*)(Pair *));
static int32_t bump(Pair *p) { return ++p->y; }
extern Pair transform(Pair (*)(Pair, int32_t *), Pair, int32_t *);
static Pair adjust(Pair p, int32_t *n) {
    *n += p.y;
    return (Pair){p.x + *n, p.y};
}
int main(void) {
    Bits bits = change((Bits){true, false, false});
    if (bits.x || !bits.y || !bits.z) return 1;
    Flag a = toggle((Flag){true, -17}, 10);
    Flag b = toggle(a, 49);
    Pair items[] = {{1, 42}, {2, 0}, {3, 39}};
    if (step(items, 2, bump) != 42 || items[2].y != 40) return 4;
    if (step(items + 1, -1, bump) != 42 || items[0].y != 43) return 5;
    int32_t n = 30;
    Pair r = transform(adjust, (Pair){7, 5}, &n);
    if (n != 35 || r.x != 42 || r.y != 5) return 2;
    if (transform(NULL, r, &n).x != 42 || transform(adjust, r, NULL).y != 5) return 3;
    Pair p = swap((Pair){-123, 789});
    return a.ready || a.value != -7 || !b.ready || b.value != 42 || p.x != 789 || p.y != -123;
}
]=])
    execute_process(COMMAND "${CC}" -shared record_abi.o -o librecord.so
        WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${CC}" -std=c11 -Werror record_caller.c -L. -lrecord "-Wl,-rpath,$ORIGIN" -o record_caller
        WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${work}/record_caller" COMMAND_ERROR_IS_FATAL ANY)

    # The last free GP register must remain available for tail when a
    # two-eightbyte argument spills. hidden also consumes a register for sret.
    check_program(wide_abi 42 [=[
struct Triple { let a: Int; let b: Int; let c: Int; }
struct Quad { let a: Int; let b: Int; let c: Int; let d: Int; }
struct Large { let left: Triple; let right: Triple; }

@c func rotate(p: Triple, yes: Bool) -> Triple {
    return if (yes) { Triple(p.c, p.a, p.b) } else { p };
}
@c func reverse(q: Quad) -> Quad { return Quad(q.d, q.c, q.b, q.a); }
@c func big(p: Large, add: Int) -> Large {
    let copy = p;
    copy.left.a = copy.left.a + add;
    copy.right = rotate(p.right, true);
    return copy;
}
@c func spill(a: Int, b: Int, c: Int, d: Int, e: Int, p: Triple, tail: Int) -> Int {
    return a + b + c + d + e + p.a + p.b + p.c + tail;
}
@c func hidden(a: Int, b: Int, c: Int, d: Int, p: Triple, tail: Int) -> Large {
    return Large(p, Triple(a + b, c + d, tail));
}
func main() -> Int {
    let t = Triple(2, 3, 4);
    let r = rotate(t, true);
    let x = hidden(1, 2, 3, 4, t, 7);
    let y = big(x, 9);
    let q = reverse(Quad(1, 2, 3, 4));
    if (r.a != 4 || r.b != 2 || r.c != 3 || q.a != 4 || q.d != 1) { return 1; }
    if (y.left.a != 11 || x.left.a != 2 || y.right.a != 7 || y.right.b != 3) { return 2; }
    return spill(1, 2, 3, 4, 5, t, 18);
}
]=])
    file(WRITE "${work}/wide_caller.c" [=[
#include <stdbool.h>
#include <stdint.h>
typedef struct { int32_t a, b, c; } Triple;
typedef struct { int32_t a, b, c, d; } Quad;
typedef struct { Triple left, right; } Large;
extern Triple rotate(Triple, bool);
extern Quad reverse(Quad);
extern Large big(Large, int32_t);
extern int32_t spill(int32_t, int32_t, int32_t, int32_t, int32_t, Triple, int32_t);
extern Large hidden(int32_t, int32_t, int32_t, int32_t, Triple, int32_t);

static bool same(Triple t, int a, int b, int c) {
    return t.a == a && t.b == b && t.c == c;
}

int main(void) {
    Triple t = {-8, 17, 101};
    if (!same(rotate(t, true), 101, -8, 17)) return 1;
    if (!same(rotate(t, false), -8, 17, 101)) return 2;
    Quad q = reverse((Quad){1, 2, 3, 4});
    if (q.a != 4 || q.b != 3 || q.c != 2 || q.d != 1) return 3;
    Large x = hidden(1, 2, 3, 4, t, -9);
    if (!same(x.left, -8, 17, 101) || !same(x.right, 3, 7, -9)) return 4;
    Large y = big(x, 50);
    if (!same(y.left, 42, 17, 101) || !same(y.right, -9, 3, 7) || x.left.a != -8) return 5;
    return spill(1, 2, 3, 4, 5, t, 7) != 132;
}
]=])
    execute_process(COMMAND "${CC}" -shared wide_abi.o -o libwide.so
        WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${CC}" -std=c11 -Wall -Werror wide_caller.c -L. -lwide "-Wl,-rpath,$ORIGIN" -o wide_caller
        WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${work}/wide_caller" COMMAND_ERROR_IS_FATAL ANY)
endif()
