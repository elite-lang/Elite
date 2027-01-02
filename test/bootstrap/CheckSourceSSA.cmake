cmake_minimum_required(VERSION 3.20)
set(suite "bootstrap source SSA")
include("${CMAKE_CURRENT_LIST_DIR}/SourceSSAChecks.cmake")

include("${CMAKE_CURRENT_LIST_DIR}/Golden.cmake")
file(COPY "${CMAKE_CURRENT_LIST_DIR}/../fixtures/bootstrap/ssa/" DESTINATION "${work}")

function(run_case id source expected)
    if(suite STREQUAL "llvm-entry")
        if(NOT ARGC EQUAL 3)
            message(FATAL_ERROR "Expected one exit code or diagnostic for ${id}")
        endif()
        file(WRITE "${path}" "${source}")
        if(expected MATCHES "^[0-9]+$")
            check_llvm("${work}/app" "${expected}")
        else()
            reject_llvm("${expected}")
        endif()
    elseif(expected MATCHES "^[0-9]+$")
        compare("${source}" "${expected}" ${ARGN})
    elseif(ARGC EQUAL 3)
        reject("${source}" "${expected}")
    else()
        message(FATAL_ERROR "Invalid SSA expectation for ${id}")
    endif()
endfunction()

# The entry package owns main. Imported functions retain distinct bindings.
function(reject_llvm expected)
    execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${path}"
        RESULT_VARIABLE status OUTPUT_VARIABLE ir ERROR_VARIABLE error)
    if(NOT status STREQUAL "1" OR NOT ir STREQUAL "" OR NOT error MATCHES "${expected}")
        message(FATAL_ERROR "Expected ${expected} without LLVM output, got ${status} ${ir} ${error}")
    endif()
endfunction()
run_goldens(ssa)
run_goldens(llvm-entry)

file(WRITE "${path}" "func main() -> Int { let x: Int; x = 7; return x; }")
check_llvm("${path}" 7)
file(READ "${root}/examples/basics/expressions.e" expressions)
compare("${expressions}" 42 "Closure" "IndirectCall" "Equal")
# Stage 0 --build returns 42 for this negative pattern, but its --run
# returns 7. Compare native and JIT paths without invoking that interpreter.
file(WRITE "${path}" [=[
func main() -> Int {
    let n = 0;
    let a = match --n { -1 => 40, 1 => 0, _ => 5 };
    return a + match n == -1 { true => 2, false => 0 };
}
]=])
check_llvm("${path}" 42)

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

# Keep the original paths so the public compiler.ir import is resolved.
foreach(example compose build_loop inline_return typed materialize reflect_branch inspect_generated builder_void inline_cleanup reuse staged_record dynamic_index)
    set(entry "${root}/examples/compiler/${example}.e")
    execute_process(COMMAND "${DRIVER}" --typed-ir "${grammar}" "${entry}"
        OUTPUT_VARIABLE typed COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${DRIVER}" --ssa "${grammar}" "${entry}"
        OUTPUT_VARIABLE ir COMMAND_ERROR_IS_FATAL ANY)
    if(example STREQUAL "compose")
        string(REGEX MATCHALL "DirectCall" calls "${ir}")
        list(LENGTH calls count)
        if(NOT count EQUAL 2 OR NOT typed MATCHES "inline")
            message(FATAL_ERROR "Expected typed inline and two remaining direct calls: ${typed} ${ir}")
        endif()
    elseif(example STREQUAL "reuse")
        string(REGEX MATCHALL "generated -> Int" defs "${ir}")
        list(LENGTH defs count)
        if(NOT count EQUAL 1)
            message(FATAL_ERROR "Expected a single materialized function: ${ir}")
        endif()
    elseif(example STREQUAL "inline_return")
        string(REGEX MATCH "generated -> Int.*" generated "${ir}")
        if(NOT generated MATCHES "phi" OR generated MATCHES "DirectCall")
            message(FATAL_ERROR "Expected inline return join: ${ir}")
        endif()
    elseif(example STREQUAL "builder_void")
        string(REGEX MATCH "generated -> Void.*" generated "${ir}")
        if(NOT generated MATCHES "DirectCall" OR generated MATCHES "return %")
            message(FATAL_ERROR "Expected a Void call and empty return: ${ir}")
        endif()
    endif()
    check_llvm("${entry}" 42)
    execute_process(COMMAND "${ELITE}" --run "${entry}" RESULT_VARIABLE reference OUTPUT_VARIABLE expected)
    execute_process(COMMAND "${DRIVER}" --run "${entry}" RESULT_VARIABLE actual OUTPUT_VARIABLE output)
    if(NOT reference STREQUAL "42" OR NOT actual STREQUAL "42" OR NOT output STREQUAL expected)
        message(FATAL_ERROR "${example}: Stage 0 [${expected}] (${reference}), bootstrap [${output}] (${actual})")
    endif()
endforeach()
