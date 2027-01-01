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
reject("func main() -> Int { return true; }" "Return type mismatch")
reject("func main() -> Int { return 12 / 2; }" "Unsupported scalar operator")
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
]=] 42 "Closure" "IndirectCall" "phi")

compare([=[
func main() -> Int {
    let x = 10;
    let outer: Fn(Int, Fn(Int, Int)) = (n: Int) => (m: Int) => x + x + n + m;
    x = 0;
    let inner = outer(12);
    let twice: Fn(Int, Int) = (n: Int) => inner(n);
    return twice(10);
}
]=] 42 "lambda" "IndirectCall")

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
]=] 42 "Closure" "IndirectCall")
