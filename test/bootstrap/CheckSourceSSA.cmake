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
