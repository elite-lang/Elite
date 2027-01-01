# A project can be checked from an unrelated working directory.
set(root "${CMAKE_CURRENT_BINARY_DIR}/project imports")
file(MAKE_DIRECTORY "${root}/library" "${root}/apps/nested" "${root}/isolated/app")
file(WRITE "${root}/.elite-root" "")
file(WRITE "${root}/library/utility.e" "func shared() -> Int { return 42; }")
file(WRITE "${root}/library/choice.e" "func sharedOnly() -> Int { return 0; }")
file(WRITE "${root}/apps/choice.e" "func sibling() -> Int { return 41; }")
file(WRITE "${root}/apps/nested/local.e" "func localValue() -> Int { return 1; }")
file(WRITE "${root}/library/local.e" "func libraryValue() -> Int { return 2; }")
file(WRITE "${root}/apps/nested/main.e" [=[
import utility;
import choice;
import local;
func main() -> Int { return shared() + sibling() - localValue(); }
]=])
execute_process(COMMAND "${ELITE}" --check "${root}/apps/nested/main.e"
                OUTPUT_VARIABLE modules COMMAND_ERROR_IS_FATAL ANY)
foreach(unit library/utility.e apps/choice.e apps/nested/local.e)
    string(FIND "${modules}" "${unit}:" found)
    if(found LESS 0)
        message(FATAL_ERROR "Expected ${unit} in ${modules}")
    endif()
endforeach()

# Nested-only directories are namespaces and must not hide library packages.
file(MAKE_DIRECTORY "${root}/compiler/ir/typed" "${root}/library/compiler")
file(WRITE "${root}/library/compiler/ir.e" "func packed() -> Int { return 42; }")
file(WRITE "${root}/apps/use_ir.e" "import compiler.ir; func main() -> Int { return packed(); }")
execute_process(COMMAND "${ELITE}" --check "${root}/apps/use_ir.e"
                OUTPUT_VARIABLE modules COMMAND_ERROR_IS_FATAL ANY)
string(FIND "${modules}" "library/compiler/ir.e:" found)
if(found LESS 0)
    message(FATAL_ERROR "Expected library/compiler/ir.e in ${modules}")
endif()

# A nested project must not pick up the enclosing project's libraries.
file(WRITE "${root}/isolated/.elite-root" "")
file(WRITE "${root}/isolated/app/main.e" "import utility;")
execute_process(COMMAND "${ELITE}" --check "${root}/isolated/app/main.e"
                RESULT_VARIABLE status ERROR_VARIABLE diagnostic)
if(NOT status EQUAL 1 OR NOT diagnostic MATCHES "package or file not found: utility")
    message(FATAL_ERROR "Expected an isolated import failure, got ${status} ${diagnostic}")
endif()

# The library search must enforce the same canonical boundary as direct imports.
if(UNIX)
    file(MAKE_DIRECTORY "${root}/isolated/library")
    file(CREATE_LINK "${root}/library/utility.e" "${root}/isolated/library/escape.e" SYMBOLIC)
    file(WRITE "${root}/isolated/app/check.e" "import escape;")
    execute_process(COMMAND "${ELITE}" --check "${root}/isolated/app/check.e"
                    RESULT_VARIABLE status ERROR_VARIABLE diagnostic)
    if(NOT status EQUAL 1 OR NOT diagnostic MATCHES "Package outside import root: escape")
        message(FATAL_ERROR "Expected symlink rejection, got ${status} ${diagnostic}")
    endif()
endif()
