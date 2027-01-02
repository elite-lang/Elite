set(work "${CMAKE_CURRENT_BINARY_DIR}/service build")
file(REMOVE_RECURSE "${work}")
file(MAKE_DIRECTORY "${work}/project/library" "${work}/cache")
file(WRITE "${work}/project/.elite-root" "")
file(WRITE "${work}/project/library/value.e" "func answer() -> Int { return 21; }\n")
file(WRITE "${work}/project/main.e" [=[
import library.value;
func main() -> Int { return answer() * 2; }
]=])

set(entry "${work}/project/main.e")
set(app "${work}/app")
set(cache "${work}/cache")

execute_process(COMMAND "${CMAKE_COMMAND}" -E env "ELITE_CACHE_LOG=1"
    "${ELITE}" --build "${entry}" -o "${app}" --cache "${cache}"
    ERROR_VARIABLE firstLog RESULT_VARIABLE status)
if(NOT status EQUAL 0 OR NOT firstLog MATCHES "cache miss")
    message(FATAL_ERROR "Expected a cache miss on the first build: ${status} ${firstLog}")
endif()
execute_process(COMMAND "${app}" RESULT_VARIABLE status)
if(NOT status EQUAL 42)
    message(FATAL_ERROR "First service build returned ${status}")
endif()

execute_process(COMMAND "${CMAKE_COMMAND}" -E env "ELITE_CACHE_LOG=1"
    "${ELITE}" --build "${entry}" -o "${app}" --cache "${cache}"
    ERROR_VARIABLE secondLog RESULT_VARIABLE status)
if(NOT status EQUAL 0 OR NOT secondLog MATCHES "cache hit")
    message(FATAL_ERROR "Expected a cache hit on the second build: ${status} ${secondLog}")
endif()
execute_process(COMMAND "${app}" RESULT_VARIABLE status)
if(NOT status EQUAL 42)
    message(FATAL_ERROR "Cached executable returned ${status}")
endif()

file(WRITE "${work}/project/library/value.e" "func answer() -> Int { return 20; }\n")
execute_process(COMMAND "${CMAKE_COMMAND}" -E env "ELITE_CACHE_LOG=1"
    "${ELITE}" --build "${entry}" -o "${app}" --cache "${cache}"
    ERROR_VARIABLE thirdLog RESULT_VARIABLE status)
if(NOT status EQUAL 0 OR NOT thirdLog MATCHES "cache miss")
    message(FATAL_ERROR "Changed dependency did not invalidate the cache: ${status} ${thirdLog}")
endif()
execute_process(COMMAND "${app}" RESULT_VARIABLE status)
if(NOT status EQUAL 40)
    message(FATAL_ERROR "Rebuilt executable returned ${status}")
endif()

file(SHA256 "${app}" before)
file(WRITE "${work}/project/main.e" "func main() -> Int { return missing; }\n")
execute_process(COMMAND "${ELITE}" --build "${entry}" -o "${app}" --cache "${cache}"
    RESULT_VARIABLE status ERROR_VARIABLE diagnostic)
file(SHA256 "${app}" after)
if(NOT status EQUAL 1 OR before STREQUAL "" OR NOT before STREQUAL after)
    message(FATAL_ERROR "Failed rebuild damaged the previous executable: ${diagnostic}")
endif()

file(WRITE "${work}/project/main.e" [=[
import library.value;
func main() -> Int { return answer() * 2; }
]=])
file(WRITE "${work}/project/library/value.e" "func answer() -> Int { return 21; }\n")

set(serveLog "${work}/serve.log")
set(serveIn "${work}/serve.in")
file(WRITE "${serveIn}" "check ${entry}\ncheck ${entry}\nbuild ${entry} -o ${app}\nstatus\nquit\n")
execute_process(COMMAND "${ELITE}" --serve --cache "${cache}" "${work}/project"
    INPUT_FILE "${serveIn}" OUTPUT_FILE "${serveLog}" ERROR_VARIABLE serveErr
    RESULT_VARIABLE status)
file(READ "${serveLog}" serveOut)
if(NOT status EQUAL 0 OR NOT serveOut MATCHES "ok" OR NOT serveOut MATCHES "ok cached")
    message(FATAL_ERROR "Serve session failed: ${status} ${serveOut} ${serveErr}")
endif()
execute_process(COMMAND "${app}" RESULT_VARIABLE status)
if(NOT status EQUAL 42)
    message(FATAL_ERROR "Serve-built executable returned ${status}")
endif()

set(parallelA "${work}/parallel-a")
set(parallelB "${work}/parallel-b")
execute_process(COMMAND bash -c
    "\"${ELITE}\" --build \"${entry}\" -o \"${parallelA}\" --cache \"${cache}\" & \"${ELITE}\" --build \"${entry}\" -o \"${parallelB}\" --cache \"${cache}\" & wait"
    RESULT_VARIABLE parallelStatus)
if(NOT parallelStatus EQUAL 0)
    message(FATAL_ERROR "Parallel builds failed: ${parallelStatus}")
endif()
execute_process(COMMAND "${parallelA}" RESULT_VARIABLE statusA)
execute_process(COMMAND "${parallelB}" RESULT_VARIABLE statusB)
if(NOT statusA EQUAL 42 OR NOT statusB EQUAL 42)
    message(FATAL_ERROR "Parallel builds returned ${statusA} and ${statusB}")
endif()
