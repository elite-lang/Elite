cmake_minimum_required(VERSION 3.20)
set(examples "${CMAKE_CURRENT_LIST_DIR}/../../examples")
# Use the implicit grammar and normal import lookup, as in the CLI.
foreach(entry IN ITEMS
        compiler/eval compiler/eval_aggregate compiler/fold compiler/fold_aggregate
        compiler/fold_call compiler/fold_loop compiler/fold_match compiler/fold_partial
        compiler/fold_scalar compiler/imports compiler/inspect compiler/link
        compiler/packages compiler/schema compiler/typed
        elp/macros/main inference/basic/main inference/callback/main
        inference/generics/main inference/predicates/main interop/c_abi
        stdlib/arena stdlib/sync stdlib/template_dependent stdlib/template_values
        stdlib/templates stdlib/threads)
    execute_process(COMMAND "${DRIVER}" --check "${examples}/${entry}.e"
        RESULT_VARIABLE status OUTPUT_VARIABLE output ERROR_VARIABLE error)
    if(NOT status STREQUAL "0" OR NOT output STREQUAL "checked\n" OR error)
        message(FATAL_ERROR "${entry}.e (${status}) ${output}${error}")
    endif()
endforeach()
