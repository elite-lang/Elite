cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/..")
set(work "${CMAKE_CURRENT_BINARY_DIR}/grammar checks")
file(MAKE_DIRECTORY "${work}")

function(compare path expected)
    execute_process(COMMAND "${DRIVER}" --sdf "${path}" WORKING_DIRECTORY "/"
        RESULT_VARIABLE status OUTPUT_VARIABLE actual ERROR_VARIABLE diagnostic)
    execute_process(COMMAND "${REFERENCE}" "${path}" ${ARGN} WORKING_DIRECTORY "/"
        RESULT_VARIABLE referenceStatus OUTPUT_VARIABLE reference ERROR_VARIABLE referenceError)
    if(NOT status STREQUAL expected OR NOT referenceStatus STREQUAL expected
       OR NOT actual STREQUAL reference OR NOT diagnostic STREQUAL referenceError)
        file(WRITE "${work}/driver.txt" "${actual}")
        file(WRITE "${work}/reference.txt" "${reference}")
        message(FATAL_ERROR "${path}: driver [${status}] ${diagnostic} Stage 0 [${referenceStatus}] ${referenceError} Compare dumps in ${work}")
    endif()
endfunction()

file(GLOB_RECURSE grammars "${root}/library/*.sdf3" "${root}/doc/design/grammar-cases/sdf3/*.sdf3")
foreach(path IN ITEMS "${root}/src/Parser/Elite.sdf3" ${grammars})
    compare("${path}" 0)
endforeach()

set(input "${work}/sample.sdf3")
file(WRITE "${input}" "module T\r\nimports B A B\r\ncontext-free sorts A B\r\nlexical syntax ID = [a-z]+ // comment\r\ncontext-free syntax\r\n A.X = \"//\" ID\r\ncontext-free priorities {A.X} > Other")
compare("${input}" 0)
foreach(text IN ITEMS "" "not a module" "module T\nlexical" "module T\n  unexpected"
        "module T\nlexical syntax\n ID = [a-z" "module T\ncontext-free syntax\n  A = \"bad")
    file(WRITE "${input}" "${text}")
    compare("${input}" 1)
endforeach()

# Stage 0 checks declaration shapes when linking, after reading the module.
foreach(text IN ITEMS "context-free syntax\n  E.Bad missing"
        "context-free syntax\n  E.Bad = \"x\" {unknown}"
        "context-free priorities\n  A >"
        "lexical restrictions\n  E -/- [z-a]"
        "lexical restrictions\n  E [a-z]")
    file(WRITE "${input}" "module T\ncontext-free sorts E\ncontext-free start-symbols E\ncontext-free syntax\n E.Ok = \"ok\"\n${text}\n")
    compare("${input}" 1 --link)
endforeach()

function(compare_tree source)
    execute_process(COMMAND "${REFERENCE}" "${source}" --ast OUTPUT_VARIABLE expected COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${DRIVER}" --ast "${root}/src/Parser/Elite.sdf3" "${source}"
        OUTPUT_VARIABLE actual COMMAND_ERROR_IS_FATAL ANY)
    if(NOT actual STREQUAL expected)
        message(FATAL_ERROR "${source}: tree mismatch\n${actual}\nExpected\n${expected}")
    endif()
endfunction()
compare_tree("${root}/compiler/main.e")
file(WRITE "${work}/records.e" "struct Box(T: Type) { let value: T; }\nstruct Row(n: Int) { let key: Int; }")
compare_tree("${work}/records.e")
