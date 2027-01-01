set(work "${CMAKE_CURRENT_BINARY_DIR}/native build")
file(MAKE_DIRECTORY "${work}")
set(app "${work}/generic app")
set(root "${CMAKE_CURRENT_LIST_DIR}/../examples/generics")
execute_process(COMMAND "${ELITE}" --build "${root}/main.e" -o "${app}"
    COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${app}" RESULT_VARIABLE status)
if(NOT status EQUAL 42)
    message(FATAL_ERROR "Generic executable returned ${status}")
endif()
execute_process(COMMAND "${ELITE}" --build "${CMAKE_CURRENT_LIST_DIR}/fixtures/packages/app"
    WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/a.out" RESULT_VARIABLE status)
if(NOT status EQUAL 12)
    message(FATAL_ERROR "Package executable returned ${status}")
endif()

file(WRITE "${work}/invalid.e" "func main(x: Int) -> Int { return x; }")
file(SHA256 "${app}" before)
foreach(input "${work}/invalid.e" "${root}/operations.e")
    execute_process(COMMAND "${ELITE}" --build -o "${app}" "${input}" RESULT_VARIABLE status)
    file(SHA256 "${app}" after)
    if(NOT status EQUAL 1 OR NOT before STREQUAL after)
        message(FATAL_ERROR "Invalid entry point accepted or previous executable damaged")
    endif()
endforeach()

# A link failure occurs after object emission and must also leave the old app intact.
file(WRITE "${work}/missing.e" "func missingSymbol() -> Int; func main() -> Int { return missingSymbol(); }")
execute_process(COMMAND "${ELITE}" --build "${work}/missing.e" -o "${app}"
    RESULT_VARIABLE status ERROR_VARIABLE diagnostic)
file(SHA256 "${app}" after)
if(NOT status EQUAL 1 OR NOT diagnostic MATCHES "missingSymbol" OR NOT before STREQUAL after)
    message(FATAL_ERROR "Unexpected failed link result: ${status} ${diagnostic}")
endif()
file(GLOB staging "${work}/.elite-*")
if(staging)
    message(FATAL_ERROR "Temporary build files left behind: ${staging}")
endif()

execute_process(COMMAND "${ELITE}" --build "${CMAKE_CURRENT_LIST_DIR}/fixtures/stdlib/process.e"
    -o "${app}" COMMAND_ERROR_IS_FATAL ANY)
set(program "${app}")
include("${CMAKE_CURRENT_LIST_DIR}/ProcessArgs.cmake")

execute_process(COMMAND "${ELITE}" --build "${CMAKE_CURRENT_LIST_DIR}/fixtures/stdlib/arena.e"
    -o "${app}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${app}" RESULT_VARIABLE status)
if(NOT status EQUAL 42)
    message(FATAL_ERROR "Arena executable returned ${status}")
endif()

execute_process(COMMAND "${ELITE}" --build "${CMAKE_CURRENT_LIST_DIR}/fixtures/stdlib/hash.e"
    -o "${app}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${app}" RESULT_VARIABLE status)
if(NOT status EQUAL 42)
    message(FATAL_ERROR "Hash collection executable returned ${status}")
endif()

execute_process(COMMAND "${ELITE}" --build "${CMAKE_CURRENT_LIST_DIR}/fixtures/stdlib/algorithms.e"
    -o "${app}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${app}" RESULT_VARIABLE status)
if(NOT status EQUAL 42)
    message(FATAL_ERROR "Collection algorithms executable returned ${status}")
endif()

execute_process(COMMAND "${ELITE}" --build "${CMAKE_CURRENT_LIST_DIR}/fixtures/stdlib/nested.e"
    -o "${app}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${app}" RESULT_VARIABLE status)
if(NOT status EQUAL 42)
    message(FATAL_ERROR "Nested template executable returned ${status}")
endif()
