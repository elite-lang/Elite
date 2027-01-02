execute_process(COMMAND "${ELITE}" --run "${CMAKE_CURRENT_LIST_DIR}/../examples/compiler/flow/main.e"
    RESULT_VARIABLE result TIMEOUT 30)
if(NOT result STREQUAL "42")
    message(FATAL_ERROR "Dataflow example returned ${result}, expected 42")
endif()
