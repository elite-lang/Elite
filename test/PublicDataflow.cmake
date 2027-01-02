execute_process(COMMAND "${ELITE}" --run "${CMAKE_CURRENT_LIST_DIR}/../examples/compiler/flow/main.e"
    RESULT_VARIABLE result TIMEOUT 30)
if(NOT result STREQUAL "42")
    message(FATAL_ERROR "Dataflow example returned ${result}, expected 42")
endif()
foreach(program IN ITEMS "${ELITE}" "${DRIVER}")
    if(program)
        execute_process(COMMAND "${program}" --run "${CMAKE_CURRENT_LIST_DIR}/../examples/compiler/propagation/main.e"
            RESULT_VARIABLE result TIMEOUT 30)
        if(NOT result STREQUAL "42")
            message(FATAL_ERROR "${program} propagation returned ${result}, expected 42")
        endif()
    endif()
endforeach()
