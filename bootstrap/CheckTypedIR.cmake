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
