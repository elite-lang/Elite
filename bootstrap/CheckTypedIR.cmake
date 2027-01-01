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
func two(x: Int, y: Int) -> Int { return x + y; }
func main() -> Int { return two(1, 2); }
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
