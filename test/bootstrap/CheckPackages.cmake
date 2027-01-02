cmake_minimum_required(VERSION 3.20)
# Stage 0 prints a sorted module map. Check membership against that map and
# separately assert deterministic dependency-first traversal and error order.
function(compare entry)
    execute_process(COMMAND "${DRIVER}" --deps "${entry}" WORKING_DIRECTORY "/"
        OUTPUT_VARIABLE actual COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${ELITE}" --check "${entry}" WORKING_DIRECTORY "/"
        OUTPUT_VARIABLE reference COMMAND_ERROR_IS_FATAL ANY)
    string(REGEX REPLACE ": [0-9]+ IR declarations\n" ";" reference "${reference}")
    # Stage 0 also emits synthetic standard template instances (Sdf::instancePrefix).
    # --deps lists source and embedded modules only.
    list(FILTER reference EXCLUDE REGEX "^[$]std[$]")
    string(REPLACE "\n" ";" units "${actual}")
    list(POP_BACK units)
    list(SORT units)
    if(NOT "${units};" STREQUAL "${reference}")
        message(FATAL_ERROR "${entry}: got [${units}], Stage 0 [${reference}]")
    endif()
    if(ARGC GREATER 1 AND NOT actual STREQUAL ARGV1)
        message(FATAL_ERROR "Dependency order [${actual}] expected [${ARGV1}]")
    endif()
endfunction()

function(reject origin message)
    execute_process(COMMAND "${DRIVER}" --deps "${root}/app" WORKING_DIRECTORY "/"
        RESULT_VARIABLE status OUTPUT_VARIABLE out ERROR_VARIABLE err)
    if(NOT status STREQUAL "1" OR NOT out STREQUAL "" OR NOT err STREQUAL "${origin}: ${message}\n")
        message(FATAL_ERROR "Unexpected driver result ${status} [${out}] [${err}]")
    endif()
    execute_process(COMMAND "${ELITE}" --diagnostics=pretty --check "${root}/app" WORKING_DIRECTORY "/"
        RESULT_VARIABLE status ERROR_VARIABLE err)
    if(NOT message MATCHES "^Import cycle")
        string(FIND "${err}" "${origin}: error:" location)
        if(location LESS 0)
            message(FATAL_ERROR "Stage 0 position differs from ${origin} in [${err}]")
        endif()
    endif()
    string(FIND "${err}" "${message}" index)
    if(status STREQUAL "0" OR index LESS 0)
        message(FATAL_ERROR "Stage 0 did not report [${message}] in [${err}]")
    endif()
endfunction()

compare("${CMAKE_CURRENT_LIST_DIR}/../../compiler")
compare("${CMAKE_CURRENT_LIST_DIR}/../../examples/basics/variant.e" "examples/basics/variant.e\n")
set(root "${CMAKE_CURRENT_BINARY_DIR}/package graph")
file(MAKE_DIRECTORY "${root}/app" "${root}/pkg" "${root}/library" "${root}/helper")
file(WRITE "${root}/.elite-root" "")
file(WRITE "${root}/syntax.e" "func ordinary() -> Int { return 42; }")
file(WRITE "${root}/app/main.e" "import syntax; func main() -> Int { return ordinary(); }")
compare("${root}/app" "syntax.e\napp/main.e\n")
# Stmt.ImportBare permits a missing semicolon only for an unquoted PATH.
foreach(bare IN ITEMS "import std.io" "import std.io // trailing comment\n" "import std.io // continued\n ;")
    file(WRITE "${root}/app/main.e" "${bare}")
    compare("${root}/app")
endforeach()
foreach(bad IN ITEMS "import \"std.io\"" "import \"std.io\" extra;")
    file(WRITE "${root}/app/main.e" "${bad}")
    execute_process(COMMAND "${DRIVER}" --deps "${root}/app" RESULT_VARIABLE status
        OUTPUT_VARIABLE out ERROR_VARIABLE err)
    if(NOT status STREQUAL "1" OR NOT out STREQUAL "" OR NOT err STREQUAL "app/main.e:1:1: invalid import\n")
        message(FATAL_ERROR "Expected invalid import for [${bad}], got ${status} [${out}] [${err}]")
    endif()
endforeach()

file(WRITE "${root}/app/main.e" "// import ignored;\r\nimport \"pkg\";\nimport std.io;\nfunc main() -> Int { let s = \"import ignored;\"; return 0; }")
file(WRITE "${root}/pkg/z.e" "import helper;")
file(WRITE "${root}/pkg/a.e" "import helper; import util;")
file(WRITE "${root}/pkg/helper.e" "func localHelper() -> Int { return 1; }")
file(WRITE "${root}/helper.e" "import wrong;")
file(WRITE "${root}/library/util.e" "import std.strings;")
file(CREATE_LINK "${root}/helper.e" "${root}/pkg/skipped.e" SYMBOLIC)
compare("${root}/app" "pkg/helper.e\n@std.records\n@std.strings\nlibrary/util.e\npkg/a.e\npkg/z.e\n@std.bytes\n@std.errors\n@std.io\napp/main.e\n")
file(WRITE "${root}/app/main.e" "import std;")
compare("${root}/app/main.e")
file(WRITE "${root}/app/main.e" "import pkg;")
file(WRITE "${root}/pkg/z.e" "import second;")
file(WRITE "${root}/pkg/a.e" "// comment\r\n  import missing;")
reject("pkg/a.e:2:10" "package or file not found: missing")
file(WRITE "${root}/pkg/a.e" "import app;")
# DFS reports the cycle in a.e before visiting its sibling z.e.
reject("pkg/a.e:1:8" "Import cycle: app/main.e -> pkg/a.e -> app/main.e")
file(WRITE "${root}/pkg/a.e" "import helper;")
reject("pkg/z.e:1:8" "package or file not found: second")
file(WRITE "${root}/pkg/a.e" "import app;")
file(WRITE "${root}/pkg/z.e" "import helper;")
reject("pkg/a.e:1:8" "Import cycle: app/main.e -> pkg/a.e -> app/main.e")
file(WRITE "${root}2.e" "")
file(CREATE_LINK "${root}2.e" "${root}/escape.e" SYMBOLIC)
file(WRITE "${root}/pkg/a.e" "import escape;")
reject("pkg/a.e:1:8" "Package outside import root: escape")

# Parent of the entry package precedes the marked root. A file precedes
# a same-named directory, and a project module shadows the embedded one.
file(MAKE_DIRECTORY "${root}/src/bin" "${root}/src/helper" "${root}/src/std")
file(WRITE "${root}/src/bin/main.e" "import helper; import std.io; import helper;")
file(WRITE "${root}/src/helper.e" "func chosen() -> Int { return 42; }")
file(WRITE "${root}/src/helper/wrong.e" "import wrong;")
file(WRITE "${root}/src/std/io.e" "func custom() -> Int { return 7; }")
compare("${root}/src/bin" "src/helper.e\nsrc/std/io.e\nsrc/bin/main.e\n")

# Archive-local imports take precedence over equally named source files.
file(MAKE_DIRECTORY "${root}/publish")
file(WRITE "${root}/publish/a.e" "import std.math; func twice(x: Int) -> Int { return x+x; }")
file(WRITE "${root}/publish/b.e" "import a; func f(x: Int) -> Int { return twice(x); }")
file(WRITE "${root}/a.e" "import wrong;")
execute_process(COMMAND "${ELITE}" --lib "${root}/publish" -o "${root}/tools.elp"
    COMMAND_ERROR_IS_FATAL ANY)
file(WRITE "${root}/app/main.e" "import tools;")
compare("${root}/app" "@std.records\n@std.math\ntools.elp/a.e\ntools.elp/b.e\napp/main.e\n")

# A corrupted directory must not leak partially decoded units.
file(APPEND "${root}/tools.elp" "trailing")
execute_process(COMMAND "${DRIVER}" --deps "${root}/app" RESULT_VARIABLE status
    OUTPUT_VARIABLE out ERROR_VARIABLE err)
if(NOT status STREQUAL "1" OR NOT out STREQUAL "" OR NOT err MATCHES "invalid binary package")
    message(FATAL_ERROR "Invalid archive accepted: ${status} [${out}] [${err}]")
endif()

# A module with both residual syntax and typed IR must appear only once.
execute_process(COMMAND "${ELITE}" --lib "${CMAKE_CURRENT_LIST_DIR}/../../test/fixtures/packages/tools"
    -o "${root}/macros.elp" COMMAND_ERROR_IS_FATAL ANY)
file(WRITE "${root}/app/main.e" "import macros;")
compare("${root}/app" "@std.records\n@std.math\nmacros.elp/macros.e\napp/main.e\n")
