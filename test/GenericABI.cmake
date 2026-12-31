set(root "${CMAKE_CURRENT_LIST_DIR}/../examples/generics")
foreach(unit operations main)
    execute_process(COMMAND "${ELITE}" --emit-llvm "${root}/${unit}.e"
        OUTPUT_FILE "${unit}.ll" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${OPT}" "-passes=default<O3>" "${unit}.ll" -o "${unit}.bc"
        COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${LLC}" -O3 -filetype=obj -relocation-model=pic "${unit}.bc" -o "${unit}.o"
        COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${NM}" --defined-only "${unit}.o"
        OUTPUT_VARIABLE symbols COMMAND_ERROR_IS_FATAL ANY)
    foreach(name combine forward)
        string(REGEX MATCHALL "[^\n]*[Tt] [^\n]*${name}[^\n]*" matches "${symbols}")
        list(LENGTH matches count)
        if(NOT count EQUAL 1)
            message(FATAL_ERROR "Expected a single ${name} entry in ${unit}.o: ${symbols}")
        endif()
    endforeach()
endforeach()
execute_process(COMMAND "${CXX}" -std=c++20 "${CMAKE_CURRENT_LIST_DIR}/GenericABI.cpp"
    operations.o "${RUNTIME}" -o generic_abi COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND ./generic_abi COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CXX}" main.o "${RUNTIME}" -o generic_app COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND ./generic_app RESULT_VARIABLE result)
if(NOT result EQUAL 42)
    message(FATAL_ERROR "Unexpected result ${result}")
endif()
