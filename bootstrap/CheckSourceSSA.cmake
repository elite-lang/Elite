cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/..")
set(grammar "${root}/src/Parser/Elite.sdf3")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap source SSA")
file(MAKE_DIRECTORY "${work}/app" "${work}/lib")
set(path "${work}/app/main.e")
set(runner "${work}/runner")
execute_process(COMMAND "${ELITE}" --build "${root}/bootstrap/SourceSSA.e" -o "${runner}"
                COMMAND_ERROR_IS_FATAL ANY)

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
    execute_process(COMMAND "${ELITE}" --run "${path}" RESULT_VARIABLE reference)
    execute_process(COMMAND "${runner}" "${grammar}" "${path}" RESULT_VARIABLE actual)
    if(NOT reference STREQUAL expected OR NOT actual STREQUAL expected)
        message(FATAL_ERROR "${source}: expected ${expected}, Stage 0 ${reference}, SSA ${actual}")
    endif()
endfunction()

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
reject("struct P { let x: Int64; } func main() -> Int { let p = P(1); return 1; }" "Expected Int, Bool or nonempty plain record")
reject("func main() -> Int { if (2147483648 > 2147483647) { return 1; } return 0; }" "Expected Int, Bool or nonempty plain record")
reject("func main() -> Int { return true; }" "Return type mismatch")
reject("func main() -> Int { return 12 / 2; }" "Unsupported scalar operator")
reject("func main() -> Int { let x: Int; x = 7; return x; }" "Scalar locals require")
