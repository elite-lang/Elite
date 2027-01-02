cmake_minimum_required(VERSION 3.20)
include("${CMAKE_CURRENT_LIST_DIR}/Golden.cmake")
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

function(reject name diagnostic source)
    set(path "${work}/${name}.e")
    file(WRITE "${path}" "${source}")
    execute_process(COMMAND "${ELITE}" --check "${path}" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${GEN}" "${path}" RESULT_VARIABLE status OUTPUT_VARIABLE out ERROR_VARIABLE error)
    if(NOT "${status}" STREQUAL "1" OR NOT "${out}" STREQUAL "" OR NOT error MATCHES "${diagnostic}")
        message(FATAL_ERROR "${name} did not fail cleanly (${status}): ${error} ${out}")
    endif()
endfunction()

function(run_case id source expected)
    if(NOT ARGC EQUAL 3)
        message(FATAL_ERROR "Expected one exit code or diagnostic for ${id}")
    elseif(expected MATCHES "^[0-9]+$")
        check_program("${id}" "${expected}" "${source}")
    else()
        reject("${id}" "${expected}" "${source}")
    endif()
endfunction()
run_goldens(typed-ir)

file(READ "${work}/logical.ll" logical)
foreach(pattern "define zeroext i1 @gate(i1 zeroext" "call zeroext i1 @gate(i1 zeroext")
    string(FIND "${logical}" "${pattern}" index)
    if(index EQUAL -1)
        message(FATAL_ERROR "Missing Boolean ABI attribute in ${pattern}")
    endif()
endforeach()

# Link a C caller against the generated code so that caller and callee do
# not share the same lowering implementation. The executable owns main.
configure_file("${CMAKE_CURRENT_LIST_DIR}/../fixtures/bootstrap/caller.c" "${work}/caller.c" COPYONLY)
execute_process(COMMAND "${CC}" -shared logical.o -o libgate.so
    WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CC}" -std=c11 -Werror caller.c -L. -lgate "-Wl,-rpath,$ORIGIN" -o caller
    WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/caller" COMMAND_ERROR_IS_FATAL ANY)

file(READ "${work}/pointer_callback.ll" callback_ir)
if(NOT callback_ir MATCHES "call i32 %" OR NOT callback_ir MATCHES "call void @llvm.trap")
    message(FATAL_ERROR "Expected a guarded indirect call")
endif()

file(READ "${work}/pointer_cursor.ll" cursor_ir)
if(NOT cursor_ir MATCHES "getelementptr %Pair," OR cursor_ir MATCHES "getelementptr inbounds %Pair, ptr [^,]+, i64 ")
    message(FATAL_ERROR "Pointer offsets require non-inbounds element GEPs")
endif()

if(ARCH MATCHES "^(x86_64|amd64|AMD64)$")
    run_goldens(typed-ir-x86_64)
    configure_file("${CMAKE_CURRENT_LIST_DIR}/../fixtures/bootstrap/record_caller.c" "${work}/record_caller.c" COPYONLY)
    execute_process(COMMAND "${CC}" -shared record_abi.o -o librecord.so
        WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${CC}" -std=c11 -Werror record_caller.c -L. -lrecord "-Wl,-rpath,$ORIGIN" -o record_caller
        WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${work}/record_caller" COMMAND_ERROR_IS_FATAL ANY)

    # The last free GP register must remain available for tail when a
    # two-eightbyte argument spills. hidden also consumes a register for sret.
    configure_file("${CMAKE_CURRENT_LIST_DIR}/../fixtures/bootstrap/wide_caller.c" "${work}/wide_caller.c" COPYONLY)
    execute_process(COMMAND "${CC}" -shared wide_abi.o -o libwide.so
        WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${CC}" -std=c11 -Wall -Werror wide_caller.c -L. -lwide "-Wl,-rpath,$ORIGIN" -o wide_caller
        WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${work}/wide_caller" COMMAND_ERROR_IS_FATAL ANY)
endif()
