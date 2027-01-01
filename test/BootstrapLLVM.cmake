set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap-llvm")
file(MAKE_DIRECTORY "${work}")
execute_process(COMMAND "${ELITE}" --emit-llvm "${CMAKE_CURRENT_LIST_DIR}/../examples/bootstrap/llvm.e"
    OUTPUT_FILE "${work}/generator.ll" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${LLC}" -filetype=obj -relocation-model=pic generator.ll -o generator.o
    WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
get_filename_component(libdir "${LLVM_LIB}" DIRECTORY)
execute_process(COMMAND "${CC}" generator.o "${LLVM_LIB}" "-Wl,-rpath,${libdir}" -o generator
    WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/generator" OUTPUT_FILE "${work}/program.ll" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${LLC}" -filetype=obj -relocation-model=pic program.ll -o program.o
    WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CC}" program.o -o program WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/program" RESULT_VARIABLE status)
if(NOT "${status}" STREQUAL "42")
    message(FATAL_ERROR "Bootstrap program returned ${status}")
endif()

# Both executions of the Elite generator must emit exactly the same module.
execute_process(COMMAND "${ELITE}" --run --load "${LLVM_LIB}" "${CMAKE_CURRENT_LIST_DIR}/../examples/bootstrap/llvm.e"
    OUTPUT_FILE "${work}/jit.ll" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CMAKE_COMMAND}" -E compare_files "${work}/program.ll" "${work}/jit.ll"
    COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${JIT}" "${work}/jit.ll" RESULT_VARIABLE status)
if(NOT "${status}" STREQUAL "42")
    message(FATAL_ERROR "JIT bootstrap program returned ${status}")
endif()
