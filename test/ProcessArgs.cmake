execute_process(COMMAND ${program} "a b" "" --check "猫"
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE result)
if(NOT result STREQUAL "42" OR NOT out STREQUAL "猫\n" OR NOT err STREQUAL "error a b\n")
    message(FATAL_ERROR "${program} returned ${result} stdout=[${out}] stderr=[${err}]")
endif()
