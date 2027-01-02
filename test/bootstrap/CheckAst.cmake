# Compare the hand-built Elite trees with the C++ parser's existing AST goldens.
set(root "${CMAKE_CURRENT_LIST_DIR}/../..")
set(source "${root}/test/fixtures/bootstrap/ast.e")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap-ast")
file(MAKE_DIRECTORY "${work}")
file(READ "${root}/test/golden/access.golden" golden)
foreach(n 1 2)
    string(REGEX MATCH ">>> ast ${n}\n([^\n]+)" found "${golden}")
    if(NOT found)
        message(FATAL_ERROR "Missing call AST ${n} in access.golden")
    endif()
    set(call${n} "${CMAKE_MATCH_1}")
endforeach()
# Preorder visits the shared identifier twice, then the rewritten argument.
set(expected "${call1}\n7\n1\n1\n6\n${call2}\n")

function(check_ast mode)
    execute_process(COMMAND ${ARGN} WORKING_DIRECTORY "${work}"
        OUTPUT_VARIABLE actual RESULT_VARIABLE status ERROR_VARIABLE errors)
    if(NOT status STREQUAL "0" OR NOT actual STREQUAL expected)
        message(FATAL_ERROR "${mode} AST check returned ${status}: ${errors}\nExpected\n${expected}Got\n${actual}")
    endif()
endfunction()

execute_process(COMMAND "${ELITE}" --build "${source}" -o "${work}/ast"
    WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
check_ast(native "${work}/ast")
check_ast(JIT "${ELITE}" --run "${source}")
