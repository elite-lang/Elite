cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/..")
set(work "${CMAKE_CURRENT_BINARY_DIR}/syntax archive")
file(MAKE_DIRECTORY "${work}/provider" "${work}/consumer/app")
# Repackage a real standard extension with an unrelated module name.
file(READ "${root}/library/variant.sdf3" grammar)
string(REPLACE "library.variant" "choices" grammar "${grammar}")
file(WRITE "${work}/provider/Choices.sdf3" "${grammar}")
configure_file("${root}/library/variant/src/rules.e" "${work}/provider/rules.e" COPYONLY)
execute_process(COMMAND "${ELITE}" --lib "${work}/provider" -o "${work}/consumer/choices.elp"
    COMMAND_ERROR_IS_FATAL ANY)
file(READ "${root}/examples/basics/variant.e" client)
string(REPLACE "library.variant" "choices" client "${client}")
function(check body expected message)
    file(WRITE "${work}/consumer/app/main.e" "${body}")
    execute_process(COMMAND "${DRIVER}" --run "${work}/consumer/app/main.e"
        WORKING_DIRECTORY "${work}/consumer" RESULT_VARIABLE code ERROR_VARIABLE error TIMEOUT 30)
    if(NOT code STREQUAL expected OR NOT error MATCHES "${message}")
        message(FATAL_ERROR "Expected ${expected} /${message}/, got ${code}: ${error}")
    endif()
endfunction()
check("${client}" 42 "")
check("import syntax choices;\n${client}" 42 "")
check("variant Choice { One } import syntax choices;" 1 "[Uu]nexpected")
check("import syntax choices; variant Choice { One, One }" 1 "Duplicate variant case")
configure_file("${work}/consumer/choices.elp" "${work}/consumer/other.elp" COPYONLY)
check("import syntax other;" 1 "expected syntax module other")
file(WRITE "${work}/provider/rules.e" "func missing(program: Syntax) -> Syntax { return program; }")
execute_process(COMMAND "${ELITE}" --lib "${work}/provider" -o "${work}/consumer/choices.elp"
    COMMAND_ERROR_IS_FATAL ANY)
check("${client}" 1 "missing syntax rule entry")
file(WRITE "${work}/provider/rules.e" "func expand(program: Syntax, other: Syntax) -> Syntax { return program; }")
execute_process(COMMAND "${ELITE}" --lib "${work}/provider" -o "${work}/consumer/choices.elp"
    COMMAND_ERROR_IS_FATAL ANY)
check("${client}" 1 "expected expand")

# Dependencies supply ordinary helper functions. Only the top-level
# package's expand is an entry point. A helper may export its own expand.
file(MAKE_DIRECTORY "${work}/author/helper" "${work}/author/plugin")
file(WRITE "${work}/author/.elite-root" "")
file(WRITE "${work}/author/helper/code.e" [=[
func rewriteValue(node: Syntax) -> Syntax { return quote { 42 }; }
func expand(program: Syntax) -> Syntax { return syntaxError("unrequested expansion"); }
]=])
file(WRITE "${work}/author/plugin/Plugin.sdf3" [=[module plugin
imports Elite
// @node Elite.Expr.Answer Elite.IntLiteral value 5
context-free syntax
  Expr.Answer = "answer!"
]=])
file(WRITE "${work}/author/plugin/rules.e" [=[
import helper;
func expand(program: Syntax) -> Syntax {
    return program.rewrite("Elite.IntLiteral", rewriteValue);
}
]=])
foreach(pkg IN ITEMS helper plugin)
    execute_process(COMMAND "${ELITE}" --lib "${work}/author/${pkg}" -o "${work}/consumer/${pkg}.elp"
        COMMAND_ERROR_IS_FATAL ANY)
endforeach()
check("import syntax plugin; func main() -> Int { return answer!; }" 42 "")
file(RENAME "${work}/consumer/helper.elp" "${work}/author/helper.elp")
check("import syntax plugin; func main() -> Int { return answer!; }" 1 "missing syntax dependency")

# The copied package now imports itself through the helper name.
configure_file("${work}/consumer/plugin.elp" "${work}/consumer/helper.elp" COPYONLY)
check("import syntax plugin; func main() -> Int { return answer!; }" 1 "cyclic syntax dependency")

# An external syntax package can target the same typed object nodes as OO.
# There is no standard syntax or views import in this client.
file(MAKE_DIRECTORY "${work}/author/shapes")
file(READ "${root}/library/oo.sdf3" grammar)
string(REPLACE "library.oo" "shapes" grammar "${grammar}")
string(REPLACE "\"class\"" "\"entity\"" grammar "${grammar}")
string(REPLACE "\"interface\"" "\"protocol\"" grammar "${grammar}")
file(WRITE "${work}/author/shapes/Shapes.sdf3" "${grammar}")
file(WRITE "${work}/author/shapes/rules.e" [=[
func expand(program: Syntax) -> Syntax {
    if (program.childCount == 0) { return syntaxError("expected declarations"); }
    return program;
}
]=])
execute_process(COMMAND "${ELITE}" --lib "${work}/author/shapes" -o "${work}/consumer/shapes.elp"
    COMMAND_ERROR_IS_FATAL ANY)
file(READ "${root}/examples/oo/interfaces.e" client)
string(REPLACE "import syntax library.oo;" "import syntax shapes;" client "${client}")
string(REPLACE "import library.oo.views;" "" client "${client}")
string(REPLACE "class " "entity " client "${client}")
string(REPLACE "interface " "protocol " client "${client}")
# A sibling source with the same basename must not mask a syntax archive.
file(WRITE "${work}/consumer/app/shapes.e" "func local() -> Int { return 0; }")
check("${client}" 42 "")
