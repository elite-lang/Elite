cmake_minimum_required(VERSION 3.20)

if(DRIVER STREQUAL "elite_bootstrap")
    set(grammar "${CMAKE_CURRENT_LIST_DIR}/../../src/Parser/Elite.sdf3")
endif()

execute_process(COMMAND "${COMPILER}" --build ${grammar} "${SOURCE}" -o "${OUTPUT}"
                COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${OUTPUT}" RESULT_VARIABLE result TIMEOUT 10)
if(NOT "${result}" STREQUAL "${EXPECTED}")
    message(FATAL_ERROR "${SOURCE} returned ${result}, expected ${EXPECTED}")
endif()
