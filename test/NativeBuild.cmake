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
set(program "${CMAKE_COMMAND}" -E env
    "ELITE_STDLIB_HOST_ENV=host-ok" "ELITE_STDLIB_EMPTY_ENV="
    "${app}")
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

# Bootstrap the driver from source at every stage, starting in the JIT.
set(driver "${CMAKE_CURRENT_LIST_DIR}/../examples/compiler/link.e")
execute_process(COMMAND "${ELITE}" --run "${driver}" -- "${driver}" "${work}/stage A"
    COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/stage A" "${driver}" "${work}/stage B" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/stage B" "${driver}" "${work}/stage C" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CMAKE_COMMAND}" -E compare_files "${work}/stage A" "${work}/stage B"
    COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CMAKE_COMMAND}" -E compare_files "${work}/stage B" "${work}/stage C"
    COMMAND_ERROR_IS_FATAL ANY)
set(input "${CMAKE_CURRENT_LIST_DIR}/fixtures/stdlib/process.e")
set(built "${work}/final app")
execute_process(COMMAND "${work}/stage C" "${input}" "${built}" COMMAND_ERROR_IS_FATAL ANY)
set(program "${CMAKE_COMMAND}" -E env
    "ELITE_STDLIB_HOST_ENV=host-ok" "ELITE_STDLIB_EMPTY_ENV="
    "${built}")
include("${CMAKE_CURRENT_LIST_DIR}/ProcessArgs.cmake")
set(program "${built}")

file(SHA256 "${program}" before)
file(WRITE "${work}/bad.ll" "invalid IR")
file(WRITE "${work}/broken source.e" "func main() -> Int { return unknownName; }")
foreach(input "${work}/bad.ll" "${work}/broken source.e" "${work}/invalid.e" "${root}/operations.e")
    execute_process(COMMAND "${work}/stage C" "${input}" "${program}"
        RESULT_VARIABLE status ERROR_VARIABLE diagnostic)
    file(SHA256 "${program}" after)
    file(GLOB staging "${work}/.elite-*")
    if(NOT status STREQUAL "1" OR NOT diagnostic OR NOT before STREQUAL after OR staging)
        message(FATAL_ERROR "Failed compilation of ${input} did not preserve the executable: ${diagnostic}")
    endif()
endforeach()

# Retain the explicit IR path and check package entry selection.
execute_process(COMMAND "${ELITE}" --emit-llvm "${CMAKE_CURRENT_LIST_DIR}/fixtures/stdlib/process.e"
    OUTPUT_FILE "${work}/process.ll" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/stage C" "${work}/process.ll" "${program}" COMMAND_ERROR_IS_FATAL ANY)
set(program "${CMAKE_COMMAND}" -E env
    "ELITE_STDLIB_HOST_ENV=host-ok" "ELITE_STDLIB_EMPTY_ENV="
    "${program}")
include("${CMAKE_CURRENT_LIST_DIR}/ProcessArgs.cmake")
set(program "${work}/final app")
execute_process(COMMAND "${work}/stage C" "${CMAKE_CURRENT_LIST_DIR}/fixtures/packages/app"
    "${program}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${program}" RESULT_VARIABLE status)
if(NOT status STREQUAL "12")
    message(FATAL_ERROR "Driver-built package returned ${status}")
endif()

# Compare both loaders on the same project. Two imports share a dependency.
set(project "${work}/loader project")
file(MAKE_DIRECTORY "${project}/apps/demo" "${project}/library" "${project}/apps/other"
    "${project}/apps/demo/choice" "${project}/empty")
file(WRITE "${project}/.elite-root" "")
file(WRITE "${project}/apps/demo/main.e" [=[
import choice;
import other;
func main() -> Int { return leftValue() + rightValue(); }
]=])
file(WRITE "${project}/apps/demo/choice.e" "import common; func leftValue() -> Int { return shared(); }")
file(WRITE "${project}/apps/other/right.e" "import common; func rightValue() -> Int { return shared(); }")
file(WRITE "${project}/apps/demo/choice/wrong.e" "invalid")
file(WRITE "${project}/apps/choice.e" "invalid")
file(WRITE "${project}/other.e" "invalid")
file(WRITE "${project}/library/common.e" "func shared() -> Int { return 21; }")
file(CREATE_LINK "${project}/other.e" "${project}/apps/other/ignored.e" SYMBOLIC)
set(entry "${project}/apps/demo/main.e")
execute_process(COMMAND "${ELITE}" --build "${entry}" -o "${work}/reference" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/stage C" "${entry}" "${program}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CMAKE_COMMAND}" -E compare_files "${work}/reference" "${program}"
    COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${program}" RESULT_VARIABLE status)
if(NOT status STREQUAL "42")
    message(FATAL_ERROR "Shared dependency returned ${status}")
endif()

function(reject_import input expected)
    foreach(compiler "${ELITE}" "${work}/stage C")
        if(compiler STREQUAL "${ELITE}")
            set(args --build "${input}" -o "${program}")
        else()
            set(args "${input}" "${program}")
        endif()
        execute_process(COMMAND "${compiler}" ${args} RESULT_VARIABLE status ERROR_VARIABLE diagnostic)
        if(NOT status STREQUAL "1" OR NOT diagnostic MATCHES "${expected}")
            message(FATAL_ERROR "${compiler} expected ${expected}, got ${status} ${diagnostic}")
        endif()
    endforeach()
endfunction()
file(WRITE "${project}/a.e" "import b; func main() -> Int { return 0; }")
file(WRITE "${project}/b.e" "import a;")
reject_import("${project}/a.e" "Import cycle: a.e -> b.e -> a.e")
reject_import("${project}/empty" "No .e files")
file(WRITE "${project}/isolated.e" "import absent;")
reject_import("${project}/isolated.e" "package or file not found: absent")
file(WRITE "${work}/outside.e" "func outside() -> Int { return 0; }")
file(CREATE_LINK "${work}/outside.e" "${project}/escape.e" SYMBOLIC)
file(WRITE "${project}/isolated.e" "import escape;")
reject_import("${project}/isolated.e" "Package outside import root: escape")

# Cross the 64 KiB read boundary before an archive import.
file(WRITE "${work}/original.e" "@public func answer() -> Int { return 42; }")
execute_process(COMMAND "${ELITE}" --lib "${work}/original.e" -o "${project}/helper.elp"
    COMMAND_ERROR_IS_FATAL ANY)
string(REPEAT "x" 68000 padding)
file(WRITE "${project}/chunks.e" "//${padding}\nimport helper; func main() -> Int { return answer(); }")
execute_process(COMMAND "${work}/stage C" "${project}/chunks.e" "${program}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${program}" RESULT_VARIABLE status)
if(NOT status STREQUAL "42")
    message(FATAL_ERROR "Chunked source with ELP import returned ${status}")
endif()

# A permanent string pool exhausts this budget even with short-lived prefixes.
find_program(PRLIMIT prlimit)
foreach(level IN ITEMS -O0 -O2)
    execute_process(COMMAND "${ELITE}" "${level}" --build "${CMAKE_CURRENT_LIST_DIR}/fixtures/stdlib/string_lifetime.e"
        -o "${program}" COMMAND_ERROR_IS_FATAL ANY)
    if(PRLIMIT)
        execute_process(COMMAND "${PRLIMIT}" --as=67108864 -- "${program}" RESULT_VARIABLE status)
    else()
        execute_process(COMMAND "${program}" RESULT_VARIABLE status)
    endif()
    if(NOT status STREQUAL "42")
        message(FATAL_ERROR "String lifetime test (${level}) returned ${status}")
    endif()
endforeach()

execute_process(COMMAND "${ELITE}" --build
    "${CMAKE_CURRENT_LIST_DIR}/../examples/stdlib/threads.e" -o "${work}/threads"
    COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/threads" RESULT_VARIABLE status TIMEOUT 10)
if(NOT status STREQUAL "42")
    message(FATAL_ERROR "Thread example returned ${status}")
endif()

execute_process(COMMAND "${ELITE}" --build
    "${CMAKE_CURRENT_LIST_DIR}/../examples/stdlib/sync.e" -o "${work}/sync"
    COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/sync" RESULT_VARIABLE status TIMEOUT 10)
if(NOT status STREQUAL "42")
    message(FATAL_ERROR "Sync example returned ${status}")
endif()

# Exercise the same staged definitions through AOT, independent of JIT availability.
foreach(example materialize fields multiply compose build_loop make_sum staged_control reuse staged_record staged_array dynamic_index staged_closure inline_return builder_void inline_cleanup)
    set(input "${CMAKE_CURRENT_LIST_DIR}/../examples/compiler/${example}.e")
    execute_process(COMMAND "${ELITE}" --build "${input}" -o "${work}/${example}"
        COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${work}/${example}" RESULT_VARIABLE status)
    if(NOT status EQUAL 42)
        message(FATAL_ERROR "${example} returned ${status}")
    endif()
endforeach()

execute_process(COMMAND "${ELITE}" --emit-ir "${CMAKE_CURRENT_LIST_DIR}/../examples/compiler/reuse.e"
    OUTPUT_VARIABLE ir COMMAND_ERROR_IS_FATAL ANY)
string(REGEX MATCHALL "FunctionDecl [^\n]*@[$]generated[0-9]+" definitions "${ir}")
list(LENGTH definitions count)
if(NOT count EQUAL 1)
    message(FATAL_ERROR "Expected one shared generated function, got ${count}")
endif()
