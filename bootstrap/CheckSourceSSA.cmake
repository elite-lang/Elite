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
    if(CC)
        execute_process(COMMAND "${LLC}" -filetype=obj -relocation-model=pic "${out}.ll" -o "${out}.o"
            COMMAND_ERROR_IS_FATAL ANY)
        execute_process(COMMAND "${CC}" "${out}.o" -o "${out}" COMMAND_ERROR_IS_FATAL ANY)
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
file(WRITE "${path}" "func main() -> Int { return 12 / 2; }")
reject_llvm("Unsupported scalar operator")
file(WRITE "${path}" "import lib.other; func main() -> Int { return 42; }")
check_llvm("${work}/app" 42)
file(WRITE "${path}" "func main() -> Int { let f: Fn(Int, Int) = (x: Int) => x; return f(42); }")
reject_llvm("cannot emit LLVM IR")
# Even an unused function parameter must not silently become i32.
file(WRITE "${path}" "func ignore(f: Fn(Int, Int)) -> Int { return 1; } func main() -> Int { return 0; }")
reject_llvm("cannot emit LLVM IR")
