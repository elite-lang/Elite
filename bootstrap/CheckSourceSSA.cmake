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
    foreach(pattern IN LISTS ARGN)
        if(NOT ir MATCHES "${pattern}")
            message(FATAL_ERROR "Missing ${pattern} in ${ir}")
        endif()
    endforeach()
    check_llvm("${path}" "${expected}")
    execute_process(COMMAND "${ELITE}" --run "${path}" RESULT_VARIABLE reference)
    execute_process(COMMAND "${runner}" "${grammar}" "${path}" RESULT_VARIABLE actual)
    if(NOT reference STREQUAL expected OR NOT actual STREQUAL expected)
        message(FATAL_ERROR "${source}: expected ${expected}, Stage 0 ${reference}, SSA ${actual}")
    endif()
endfunction()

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
]=] 14 "Bool = Equal" "Bool = NotEqual" "phi")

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
reject("struct P { let x: Int; } func f(p: P) -> Int { p.x = 4; return p.x; }" "Field assignment requires a mutable local")
reject("struct P { let x: Int; } func main() -> Int { let p = P(3); p.x = true; return p.x; }" "Field assignment type mismatch")
reject("struct P { let x: Float; } func main() -> Int { let p = P(1.0); return 1; }" "Expected Int, Int64, Bool, String or nonempty plain record")
compare("func main() -> Int { if (2147483648 > 2147483647) { return 1; } return 0; }" 1 "Int64 = int64" "Extend")
reject("func main() -> Int { return true; }" "Return type mismatch")
reject("func main() -> Int { return 12 / 2; }" "Unsupported scalar operator")
reject("func main() -> Int { let x: Int; x = 7; return x; }" "Scalar locals require")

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
file(WRITE "${path}" "func main() -> Int { return 12 / 2; }")
reject_llvm("Unsupported scalar operator")
file(WRITE "${path}" "import lib.other; func main() -> Int { return 42; }")
check_llvm("${work}/app" 42)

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
file(READ "${root}/compiler/sema/Types.e" types)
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
reject([=[func main() -> Int { return len("x"[true:]); }]=] "Expected Int slice bounds")
