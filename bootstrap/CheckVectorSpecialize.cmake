cmake_minimum_required(VERSION 3.20)
set(path "${CMAKE_CURRENT_LIST_DIR}/../test/fixtures/stdlib/vector-specialize.e")
foreach(compiler IN ITEMS "${ELITE}" "${DRIVER}")
    execute_process(COMMAND "${compiler}" --check "${path}"
                    RESULT_VARIABLE status OUTPUT_VARIABLE output ERROR_VARIABLE error TIMEOUT 30)
    if(NOT status STREQUAL "0")
        message(FATAL_ERROR "${compiler} failed to check direct Vector specialization: ${output}${error}")
    endif()
endforeach()
