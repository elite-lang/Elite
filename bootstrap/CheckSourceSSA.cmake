cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/..")
set(grammar "${root}/src/Parser/Elite.sdf3")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap source SSA")
file(MAKE_DIRECTORY "${work}/app" "${work}/lib")
set(path "${work}/app/main.e")
set(runner "${work}/runner")
execute_process(COMMAND "${ELITE}" --build "${root}/bootstrap/SourceSSA.e" -o "${runner}"
                COMMAND_ERROR_IS_FATAL ANY)

# Feed only the standalone driver's output to LLVM. Never pass the source
# or the Stage 0 reference module to the backend under test.
function(check_llvm entry expected)
    execute_process(COMMAND "${DRIVER}" --run "${entry}" WORKING_DIRECTORY "/" RESULT_VARIABLE result)
    if(NOT result STREQUAL expected)
        message(FATAL_ERROR "Bootstrap --run returned ${result}, expected ${expected}")
    endif()
    set(out "${work}/program")
    execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${entry}"
        WORKING_DIRECTORY "/" OUTPUT_FILE "${out}.ll" COMMAND_ERROR_IS_FATAL ANY)
    if(OPT)
        execute_process(COMMAND "${OPT}" -passes=verify -disable-output "${out}.ll" COMMAND_ERROR_IS_FATAL ANY)
    endif()
    execute_process(COMMAND "${JIT}" "${out}.ll" RESULT_VARIABLE jit)
    if(NOT jit STREQUAL expected)
        message(FATAL_ERROR "LLVM JIT returned ${jit}, expected ${expected}")
    endif()
    # Exercise the LLVM C API backend independently of the textual emitter.
    execute_process(COMMAND "${DRIVER}" --build "${grammar}" "${entry}" -o "${out}.native"
        WORKING_DIRECTORY "/" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${out}.native" RESULT_VARIABLE built TIMEOUT 5)
    if(NOT built STREQUAL expected)
        message(FATAL_ERROR "Bootstrap --build returned ${built}, expected ${expected}")
    endif()
    if(CC)
        execute_process(COMMAND "${LLC}" -filetype=obj -relocation-model=pic "${out}.ll" -o "${out}.o"
            COMMAND_ERROR_IS_FATAL ANY)
        execute_process(COMMAND "${CXX}" "${out}.o" "${RUNTIME}" -o "${out}" COMMAND_ERROR_IS_FATAL ANY)
        execute_process(COMMAND "${out}" RESULT_VARIABLE native)
        if(NOT native STREQUAL expected)
            message(FATAL_ERROR "Native program returned ${native}, expected ${expected}")
        endif()
    endif()
endfunction()

function(compare source expected)
    file(WRITE "${path}" "${source}\n")
    execute_process(COMMAND "${DRIVER}" --ssa "${grammar}" "${path}"
        RESULT_VARIABLE status OUTPUT_VARIABLE ir ERROR_VARIABLE error)
    if(NOT status STREQUAL "0" OR NOT ir MATCHES "main -> Int")
        message(FATAL_ERROR "Cannot lower ${source}: ${error} ${ir}")
    endif()
    set(patterns ${ARGN})
    list(REMOVE_ITEM patterns SSA_ONLY)
    foreach(pattern IN LISTS patterns)
        if(NOT ir MATCHES "${pattern}")
            message(FATAL_ERROR "Missing ${pattern} in ${ir}")
        endif()
    endforeach()
    if(NOT "SSA_ONLY" IN_LIST ARGN)
        check_llvm("${path}" "${expected}")
    endif()
    execute_process(COMMAND "${ELITE}" --run "${path}" RESULT_VARIABLE reference)
    execute_process(COMMAND "${runner}" "${grammar}" "${path}" RESULT_VARIABLE actual)
    if(NOT reference STREQUAL expected OR NOT actual STREQUAL expected)
        message(FATAL_ERROR "${source}: expected ${expected}, Stage 0 ${reference}, SSA ${actual}")
    endif()
endfunction()

compare([=[
struct Pair { let x: Int; let y: Int; }
func snapshot(p: *Pair) -> Pair { return *p; }
func main() -> Int {
    let pair = Pair(12, 20);
    let copy = snapshot(&pair);
    pair.x += 10;
    return copy.x + copy.y + pair.x - 12;
}
]=] 42 "Pack" "Extract" "Load")

compare([=[
struct Point { let x: Int; let y: Int; }
struct Item { let pt: Point; let active: Bool; }
func make(n: Int) -> Item {
    if (n < 0) { return Item(Point(1, 2), false); }
    return Item(Point(n, n + 2), true);
}
func relay(n: Int) -> Item {
    if (n == 20) { return make(n); }
    return relay(n + 1);
}
func total(p: Item) -> Int {
    if (p.active) { return p.pt.x + p.pt.y; }
    return 0;
}
func main() -> Int { return total(relay(17)) + total(make(-1)); }
]=] 42 "Tuple:IIB = Pack" "Tuple:IIB = DirectCall" "Extract")

compare([=[
struct Pair { let x: Int; let y: Int; }
func pair(n: Int) -> Pair { return Pair(n, n + 1); }
func main() -> Int {
    let n = 1;
    let a = pair(n++);
    let b = pair(n++).y;
    return a.x + a.y + b + n;
}
]=] 9 "Tuple:II = Pack" "Tuple:II = DirectCall" "Extract")

compare([=[
struct Flag { let ok: Bool; }
func ready(x: Int) -> Flag { return Flag(x > 2); }
func main() -> Int {
    let f = ready(0);
    let n = 0;
    while (!f.ok) {
        n++;
        f = ready(n);
    }
    return n;
}
]=] 3 "Tuple:B = Pack" "Tuple:B = DirectCall" "Extract")

compare([=[
struct Pair { let x: Int; let y: Int; }
func update(p: *Pair) -> Int {
    p.x += 10;
    return p.x + p.y;
}
func main() -> Int {
    let pair = Pair(12, 20);
    return update(&pair);
}
]=] 42 "Alloca" "FieldGEP" "Load" "Store" "DirectCall")

compare([=[
struct Pair { let x: Int; let y: Int; }
struct Box { let active: Bool; let pair: Pair; }
func change(b: *Box, alias: *Int) -> Int {
    b.active = true;
    b.pair.y += 2;
    *alias = *alias + 5;
    return b.pair.y;
}
func main() -> Int {
    let box = Box(false, Pair(1, 15));
    let copy = box;
    let n = change(&box, &box.pair.y);
    if (box.active && !copy.active && copy.pair.y == 15) { return n + box.pair.y - 2; }
    return 0;
}
]=] 42 "FieldGEP" "Bool = Load")

compare([=[
struct Pair { let x: Int; let y: Int; }
func main() -> Int {
    let pair = Pair(20, 21);
    let p = &pair;
    let end = 1 + p;
    let back = end - 1;
    return back.x + back.y + Int(end - p);
}
]=] 42 "GEP" "BackGEP" "Distance")

compare([=[
func add(p: *Int, n: Int) -> Int {
    if (n == 0) { return *p; }
    *p += 2;
    return add(p, n - 1);
}
func main() -> Int {
    let x = 32;
    add(&x, 5);
    return x;
}
]=] 42 "Store" "Load")

compare([=[
struct Pair { let x: Int; let y: Int; }
struct Item { let pair: Pair; let active: Bool; }
func sum(a: Item, b: Int) -> Int {
    if (a.active) { return a.pair.x + a.pair.y + b; }
    return b;
}
func main() -> Int {
    let a = Item(Pair(10, 20), true);
    let copy = a;
    a.pair.x += 2;
    return sum(copy, a.pair.x);
}
]=] 42 "Bool = parameter")

compare([=[
struct Point { let x: Int; let y: Int; }
func main() -> Int {
    let p = Point(1, 2);
    if (p.x < p.y) { p.x = 40; } else { p.y = 20; }
    return p.x + p.y;
}
]=] 42 "phi")

compare([=[
struct Pair { let x: Int; let y: Int; }
func main() -> Int {
    let p = Pair(1, 2);
    for (let i = 0; i < 5; i++) { p = Pair(p.y, p.x + p.y); }
    return p.x + p.y;
}
]=] 34 "phi")

compare([=[
struct Pair { let x: Int; let y: Int; }
func sub(p: Pair) -> Int { return p.y - p.x; }
func main() -> Int {
    let n = 0;
    let v = Pair(n++, n++).x;
    return n * 10 + sub(Pair(n++, n++)) + v;
}
]=] 21 "DirectCall")

compare([=[
func main() -> Int {
    let total = 0;
    for (let i = 0; i < 7; i++) {
        if (i == 0) { continue; }
        total += twice(i);
    }
    return total;
}
func twice(x: Int) -> Int { return x * 2; }
]=] 42 "phi" "branch" "DirectCall" "Multiply")

compare([=[
func main() -> Int { return sum(6, true); }
func sum(x: Int, active: Bool) -> Int {
    if (active && x > 0) { return x + sum(x - 1, active); }
    return 0;
}
]=] 21 "Bool = parameter" "DirectCall")

compare([=[
func main() -> Int {
    let x = 0;
    let n = 0;
    while (true) {
        x++;
        if (x > 6) { break; }
        n = n + x;
    }
    return n;
}
]=] 21 "phi")

file(WRITE "${work}/lib/helper.e" "func pick(x: Bool) -> Int { if (x) { return 11; } return 12; }
func pick(x: Int) -> Int { return x + 1; }")
compare([=[
import lib.helper;
func main() -> Int {
    let n = 0;
    if (true || n++ > 0) { n += pick(false); }
    return pick(n);
}
]=] 13 "DirectCall" "Bool = bool")

compare([=[
func same(a: Bool, b: Bool) -> Bool { return !a != b; }
func main() -> Int {
    let n = 5;
    if (same(false, false)) { n = -n; } else { n = 0; }
    return 9 - n;
}
]=] 14 "Bool = Not %" "Int = Negate %" "Bool = NotEqual" "phi")

compare([=[
func main() -> Int {
    let n = -7;
    if (n <= -1 && n >= -8 && n < 0 && 0 > n) { return -n * 6; }
    return 0;
}
]=] 42 "LessEqual")

compare([=[
func odd(x: Int) -> Bool { if (x == 0) { return false; } return even(x - 1); }
func even(x: Int) -> Bool { if (x == 0) { return true; } return odd(x - 1); }
func main() -> Int { if (odd(7)) { return 23; } return 0; }
]=] 23 "DirectCall")

file(WRITE "${work}/lib/series.e" [=[
func sum(x: Int) -> Int {
    if (x <= 0) { return 0; }
    return x + sum(x - 1);
}
]=])
compare([=[
import lib.series;
func main() -> Int {
    let n = 0;
    for (let i = 0; i < 2; i++) { n += sum(6); }
    return n;
}
]=] 42 "phi" "DirectCall" "LessEqual")

function(reject source expected)
    file(WRITE "${path}" "${source}\n")
    execute_process(COMMAND "${DRIVER}" --ssa "${grammar}" "${path}"
        RESULT_VARIABLE status OUTPUT_VARIABLE ir ERROR_VARIABLE error)
    if(NOT status STREQUAL "1" OR NOT ir STREQUAL "" OR NOT error MATCHES "main.e:[0-9]+:[0-9]+: ${expected}")
        message(FATAL_ERROR "Expected ${expected} with no partial output, got ${status} ${ir} ${error}")
    endif()
endfunction()
reject("func escape() -> *Int { let x = 1; return &x; }" "Pointer results may escape local storage")
reject("struct P { let x: Int; } func f(p: *const P) -> Int { p.x = 1; return p.x; }" "Field assignment requires a mutable local")
reject("struct P { let x: Int; } func f(p: P) -> Int { p.x = 4; return p.x; }" "Field assignment requires a mutable local")
reject("struct P { let x: Int; } func main() -> Int { let p = P(3); p.x = true; return p.x; }" "Field assignment type mismatch")
reject("struct P { let x: Float; } func main() -> Int { let p = P(1.0); return 1; }" "Unsupported Typed IR expression: FloatLiteral")
compare("func main() -> Int { if (2147483648 > Int64(2147483647)) { return 17; } return 0; }" 17 "Int64 = int64" "Extend")
reject("func main() -> Int { return true; }" "Return type mismatch")
compare([=[
func main() -> Int {
    let x = 5;
    let mix = ((~x & 15) | (1 << 4)) ^ (12 >> 2);
    let n = -13;
    return mix + (n / 3) - (n % 3);
}
]=] 22 "Complement %" "BitAnd" "BitOr" "BitXor" "ShiftLeft" "ShiftRight" "Divide" "Remainder")
reject("func main() -> Int { let x: Int; x = 7; return x; }" "Scalar locals require")

compare([=[
func makeAdder(x: Int) -> Fn(Int, Int) { return (n: Int) => x + n; }
func apply(f: Fn(Int, Int), n: Int) -> Int { return f(n); }
func inc(n: Int) -> Int { return n + 1; }
func main() -> Int {
    let a = makeAdder(10);
    let b = makeAdder(20);
    let f: Fn(Int, Int) = inc;
    if (a(1) == 11) { f = b; }
    return apply(f, a(12));
}
]=] 42 SSA_ONLY "Closure" "IndirectCall" "phi")

compare([=[
func main() -> Int {
    let x = 10;
    let outer: Fn(Int, Fn(Int, Int)) = (n: Int) => (m: Int) => x + x + n + m;
    x = 0;
    let inner = outer(12);
    let twice: Fn(Int, Int) = (n: Int) => inner(n);
    return twice(10);
}
]=] 42 SSA_ONLY "lambda" "IndirectCall")

compare([=[
func main() -> Int {
    let x = 0;
    for (let i = 0; i < 4; i++) {
        defer x = x * 2;
        defer x += 1;
        if (i == 0) { continue; }
        if (i == 2) { break; }
    }
    defer x = 0;
    return x;
}
]=] 14 "Multiply" "phi")

compare([=[
func choose(x: Int) -> Fn(Int, Int) {
    let g: Fn(Int, Int) = (n: Int) => n + x;
    let h: Fn(Int, Int) = (x: Int) => x + 100;
    defer g = h;
    return g;
}
func main() -> Int {
    let add = choose(2);
    let other = choose(7);
    return add(other(33));
}
]=] 42 SSA_ONLY "Closure" "IndirectCall")

# The entry package owns main. Imported functions retain distinct bindings.
file(WRITE "${work}/lib/other.e" "func main() -> Int { return 99; }")
file(WRITE "${path}" "import lib.other; func helper() -> Int { return 7; }")
function(reject_llvm expected)
    execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${path}"
        RESULT_VARIABLE status OUTPUT_VARIABLE ir ERROR_VARIABLE error)
    if(NOT status STREQUAL "1" OR NOT ir STREQUAL "" OR NOT error MATCHES "${expected}")
        message(FATAL_ERROR "Expected ${expected} without LLVM output, got ${status} ${ir} ${error}")
    endif()
endfunction()
reject_llvm("missing func main")
file(WRITE "${path}" "func main(x: Int) -> Int { return x; }")
reject_llvm("expected one func main")
file(WRITE "${path}" "func main() -> Int { let x: Int; x = 7; return x; }")
reject_llvm("Scalar locals require")
file(WRITE "${path}" "import lib.other; func main() -> Int { return 42; }")
check_llvm("${work}/app" 42)
file(WRITE "${path}" "func main() -> Int { let f: Fn(Int, Int) = (x: Int) => x; return f(42); }")
reject_llvm("cannot emit LLVM IR")
# Even an unused function parameter must not silently become i32.
file(WRITE "${path}" "func ignore(f: Fn(Int, Int)) -> Int { return 1; } func main() -> Int { return 0; }")
reject_llvm("cannot emit LLVM IR")

# A tuple result and an escaping closure have independent snapshot lifetimes.
compare([=[
struct Pair { let x: Int; let y: Int; }
func pair(n: Int) -> Pair { return Pair(n, 2); }
func add(n: Int) -> Fn(Int, Int) { return (x: Int) => x + n; }
func main() -> Int {
    let f = add(10);
    let p = pair(30);
    return f(p.x) + p.y;
}
]=] 42 SSA_ONLY "Tuple:II = Pack" "Extract" "Closure" "IndirectCall")

compare([=[
struct Word { let s: String; }
func trim(w: Word) -> String { return w.s[1:]; }
func main() -> Int {
    let s = "";
    for (let i = 0; i < 3; i++) { s += "a"; }
    let t = trim(Word(s + "中"));
    if (t[:2] == "aa" && t != "aa") { return len(t); }
    return 0;
}
]=] 5 "String = parameter" "String = phi" "Concat" "Slice" "Length")

# Compile the entire type rules module, including candidate iteration and literal bounds.
file(READ "${root}/compiler/typesystem/types/Types.e" types)
set(entry [=[
func main() -> Int {
    if (commonType("Int8", "Int16", true) != "Int16") { return 1; }
    if (!fitsLiteral(4294967295, "UInt32") || fitsLiteral(4294967296, "UInt32")) { return 2; }
    if (fitsLiteral(Int64(-1), "Int")) { return 3; }
    return numericWidth(binaryType("+", "Int", "Int64", true));
}
]=])
compare("${types}\n${entry}" 64 "Strings" "Count" "Index" "Int64 = phi" "Int64 = Multiply")

compare([=[
struct P { let x: Int64; }
func foo(x: Int64) -> Int64 { let y: Int64 = 1; y += 1; return x + y; }
func main() -> Int { let p = P(1); if (foo(1) == 3 && p.x == 1) { return 7; } return 0; }
]=] 7 "Extend" "Int64 = DirectCall")

compare([=[
func main() -> Int {
    let a = ["x", "y"];
    let b = a;
    if (len(a) == 2) { a = ["z", "q"]; }
    if (a[0] == "z" && b[0] == "x") { return 42; }
    return 0;
}
]=] 42 "phi" "Index")

compare([=[
struct Token { let text: String; let n: Int; }
func token(s: String) -> Token { return Token(s[1:4], len(s)); }
func main() -> Int {
    let t = token("a\"\\\nb");
    if (t.text == "\"\\\n" && t.text[1:1] == "") { return t.n; }
    return 0;
}
]=] 5 "Tuple:SI" "Extract")
compare([=[
func byte(s: string, i: Int) -> Int { return Int(s[i]); }
func main() -> Int {
    let text: string = "a猫!";
    if (typeName(typeOf(text)) == typeName(String) && typeName(string) == "String") {
        return byte(text[1:], 0);
    }
    return 0;
}
]=] 231 "ByteAt" "Slice")
compare([=[
func main() -> Int {
    let n = 0;
    if (typeName(typeOf(n++)) == "Int32" && typeName(Float) == "Float64" && n == 0) {
        return 42;
    }
    return 0;
}
]=] 42 "String = string")
reject([=[func main() -> Int { return Int("a"[1]); }]=] "String index out of bounds")
reject([=[func main() -> Int { let string = 4; return len(typeName(string)); }]=] "Expected a type")
reject([=[func main() -> Int { return len(typeName(NoSuchType)); }]=] "Unknown type: NoSuchType")
reject([=[func main() -> Int { return len("x"[true:]); }]=] "Expected Int slice bounds")
reject([=[func main() -> Int { let a = ["a", "b"]; a[0] = "c"; return 0; }]=] "Unsupported array element update")

compare([=[
struct Pair { let x: Int; let y: Int; }
func field(p: *Pair) -> *Int { return &p.y; }
func forward(p: *Pair) -> *Int { return field(p); }
func main() -> Int {
    let pair = Pair(2, 39);
    let q = forward(&pair);
    *q += 1;
    return pair.x + pair.y;
}
]=] 42 "FieldGEP" "[*]I = DirectCall")
compare([=[
func choose(a: *Int, b: *Int, flag: Bool) -> *Int {
    let p = a;
    if (flag) { p = b; }
    return p;
}
func main() -> Int {
    let x = 1;
    let y = 42;
    let q = choose(&x, &y, true);
    return *q;
}
]=] 42 "[*]I = phi" "[*]I = DirectCall")
reject("func id(p: *Int) -> *Int { return p; }
func bad() -> *Int { let x = 42; return id(&x); }" "Pointer results may escape local storage")
reject("func bad(p: *Int, flag: Bool) -> *Int {
    let x = 42; let q = p; if (flag) { q = &x; } return q;
}" "Pointer results may escape local storage")
reject("func bad(p: *Int, flag: Bool) -> *Int {
    let x = 42; let q = p; let r = p; while (flag) { q = r; r = &x; } return q;
}" "Pointer results may escape local storage")
reject("struct Pair { let x: Int; let y: Int; }
func bad() -> *Int { let pair = Pair(1, 2); return &pair.y; }" "Pointer results may escape local storage")

# The scratch pointer is used, but only the caller's pointer can be returned.
compare([=[
func forward(p: *Int) -> *Int {
    let scratch = 0;
    return swap(p, &scratch);
}
func swap(a: *Int, b: *Int) -> *Int { return second(b, a); }
func second(tmp: *Int, result: *Int) -> *Int { *tmp = 3; return result; }
func main() -> Int { let x = 42; let q = forward(&x); return *q; }
]=] 42 "[*]I = DirectCall")
compare([=[
func pick(n: Int, p: *Int, tmp: *Int) -> *Int {
    if (n == 0) { return p; }
    return relay(n - 1, tmp, p);
}
func relay(n: Int, tmp: *Int, p: *Int) -> *Int { return pick(n, p, tmp); }
func forward(p: *Int) -> *Int { let x = 0; return pick(2, p, &x); }
func main() -> Int { let x = 42; let q = forward(&x); return *q; }
]=] 42 "[*]I = DirectCall")
reject("func bad(p: *Int) -> *Int { let x = 42; return swap(&x, p); }
func swap(a: *Int, b: *Int) -> *Int { return second(b, a); }
func second(tmp: *Int, result: *Int) -> *Int { return result; }" "Pointer results may escape local storage")
reject("func bad(p: *Int) -> *Int { let x = 42; return pick(1, p, &x); }
func pick(n: Int, a: *Int, b: *Int) -> *Int {
    if (n == 0) { return a; }
    return pick(n - 1, b, a);
}" "Pointer results may escape local storage")

# Compound stores evaluate the address once. Both short-circuit arms skip calls++.
compare([=[
func target(p: *Int, calls: *Int) -> *Int {
    *calls += 1;
    return p;
}
func main() -> Int {
    let calls = 0;
    let x = 39;
    *target(&x, &calls) += 2;
    if (false && calls++ > 0) { return 1; }
    if (true || calls++ > 0) { return x + calls; }
    return 0;
}
]=] 42 "[*]I = DirectCall" "Bool = phi")
