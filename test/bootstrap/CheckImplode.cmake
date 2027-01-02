cmake_minimum_required(VERSION 3.20)
include("${CMAKE_CURRENT_LIST_DIR}/CompareSdf.cmake")
set(root "${CMAKE_CURRENT_LIST_DIR}/../..")
set(work "${CMAKE_CURRENT_BINARY_DIR}/implode checks")
file(MAKE_DIRECTORY "${work}")
set(elite "${root}/src/Parser/Elite.e")
set(input "${work}/sample.e")
foreach(path IN ITEMS compiler/main.e compiler/parser/sglr/Sglr.e compiler/parser/implode/Implode.e)
    compare_command(0 --parse "${elite}" "${root}/${path}" --ast)
endforeach()
file(WRITE "${input}" [=[struct Pair(T: Type) { let x: T; }
struct Buf(T: Type, n: Int) { let xs: [T; n]; }
func log(x: Int, ...) -> Int;
@intrinsic("popcount") func ones(T: Type, x: T) -> T;
@asm("x86:mov $0, $1\nadd $0, $2") func sum(a: Int, b: Int) -> Int;
return 18446744073709551615;
]=])
compare_command(0 --parse "${elite}" "${input}" --ast)
file(WRITE "${input}" "return 18446744073709551616;")
compare_command(1 --parse "${elite}" "${input}" --ast)
file(WRITE "${input}" "struct Bad(n: Float) {}")
compare_command(1 --parse "${elite}" "${input}" --ast)
file(WRITE "${input}" "return (1;")
compare_command(1 --parse "${elite}" "${input}" --ast)

set(grammar "${work}/pair.e")
file(WRITE "${grammar}" [=[syntax Pair
sorts E
start E
tokens ID = [a-z]+
rules E.Pair = ID "," ID
]=])
file(WRITE "${input}" "a,b")
compare_command(0 --parse "${grammar}" "${input}" --ast)
file(WRITE "${input}" "a")
compare_command(0 --parse "${grammar}" "${input}" --ast --start ID)

function(extension source expected)
    file(WRITE "${input}" "${source}")
    execute_process(COMMAND "${DRIVER}" --parse ${ARGN} --ast WORKING_DIRECTORY "/"
        RESULT_VARIABLE status OUTPUT_VARIABLE actual ERROR_VARIABLE errors)
    if(NOT status STREQUAL "0" OR NOT actual STREQUAL "${expected}\n" OR errors)
        message(FATAL_ERROR "${source}: returned ${status}, ${errors} expected ${expected}, got ${actual}")
    endif()
endfunction()
extension("return mut ref x;"
    [=[Elite.Program(statements=[Elite.ReturnStmt(value=Elite.UnaryExpr(op="mut ref", operand=Elite.Identifier(name="x")))])]=]
    "${root}/library/ownership/Ownership.e" "${input}" "${elite}")
extension("twice!(x)"
    [=[Elite.CallExpr(callee=Elite.Identifier(name="twice"), arguments=[Elite.Identifier(name="x")])]=]
    "${root}/test/fixtures/scoped/MathSyntax.e" "${input}" "${root}/test/fixtures/Power.e" "${elite}" --start Expr)

execute_process(COMMAND "${ELITE}" --build "${root}/test/fixtures/bootstrap/implode.e" -o "${work}/check"
    WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/check" "${elite}" 10 WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
