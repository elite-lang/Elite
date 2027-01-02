cmake_minimum_required(VERSION 3.20)
include("${CMAKE_CURRENT_LIST_DIR}/CompareSdf.cmake")
set(root "${CMAKE_CURRENT_LIST_DIR}/../..")
set(work "${CMAKE_CURRENT_BINARY_DIR}/parser checks")
file(MAKE_DIRECTORY "${work}")
set(grammar "${work}/grammar.sdf3")
set(input "${work}/input.txt")
function(check_grammar text)
    file(WRITE "${grammar}" "${text}")
    compare_command(0 --lr "${grammar}")
endfunction()
function(parse expected text)
    file(WRITE "${input}" "${text}")
    compare_command("${expected}" --parse "${grammar}" "${input}" --tree ${ARGN})
endfunction()

# Exact kernel numbering, shifts, production gotos, reductions and accept.
set(elite "${root}/src/Parser/Elite.sdf3")
set(power "${root}/test/fixtures/Power.sdf3")
compare_command(0 --lr "${elite}")
compare_command(0 --lr "${power}" "${elite}")
foreach(source IN ITEMS compiler/main.e compiler/parser/Sglr.e)
    compare_command(0 --parse "${elite}" "${root}/${source}" --tree)
endforeach()
file(WRITE "${input}" "2 ** 3 ** 4 + 1")
compare_command(0 --parse "${power}" "${input}" "${elite}" --start Expr --tree)
file(WRITE "${input}" "func f() -> Int { return (1 + 2; }")
compare_command(1 --parse "${elite}" "${input}")
compare_command(0 --parse "${elite}" "${input}" --recover 1)

include("${CMAKE_CURRENT_LIST_DIR}/Golden.cmake")
function(run_case id text expected)
    # Remove only the golden line terminator. EOF is significant for recovery.
    string(REGEX REPLACE "\n$" "" text "${text}")
    set(grammar "${CMAKE_CURRENT_LIST_DIR}/../fixtures/bootstrap/parser/${group}.sdf3")
    if(NOT group STREQUAL last_group)
        compare_command(0 --lr "${grammar}")
        set(last_group "${group}" PARENT_SCOPE)
    endif()
    if(ARGC EQUAL 4 AND ARGV3 MATCHES "^[0-9]+$")
        parse("${expected}" "${text}" --recover "${ARGV3}")
    elseif(ARGC EQUAL 3)
        parse("${expected}" "${text}")
    else()
        message(FATAL_ERROR "Invalid recovery budget for ${group} ${id}")
    endif()
endfunction()
run_goldens(parser)

set(cases "${root}/doc/design/grammar-cases/sdf3")
set(deps "${cases}/Base.sdf3" "${cases}/Wrap.sdf3" "${cases}/Ref.sdf3")
file(WRITE "${input}" "( r )")
compare_command(0 --parse "${cases}/Both.sdf3" "${input}" ${deps} --tree)
compare_command(1 --parse "${cases}/Conflict.sdf3" "${input}" ${deps} --tree)

# Exclude one interpretation before packing, even when another extension
# accepts the same bytes. Repeat a module to exercise disjoint ranges.
compare_command(0 --parse "${cases}/Conflict.sdf3" "${input}" ${deps} --tree --scope Ref 0 1)
compare_command(1 --parse "${cases}/Conflict.sdf3" "${input}" ${deps} --tree --scope Ref 0 1 --scope Ref 2 3)
compare_command(1 --parse "${cases}/Both.sdf3" "${input}" ${deps} --scope Ref 0 1)

# Whitespace belongs to the embedded language on both inner boundaries.
set(inner "${work}/inner.sdf3")
file(WRITE "${inner}" [=[module Inner
context-free sorts Expr
lexical syntax
  LAYOUT = [\t]
  ID = [a-z]+
lexical restrictions
  ID -/- [a-z]
context-free syntax
  Expr.Pair = ID ID
]=])
file(WRITE "${grammar}" [=[module Outer
imports Inner
context-free sorts Expr
context-free start-symbols Outer.Expr
lexical syntax LAYOUT = [\ ]
context-free syntax
  Outer.Expr.Wrap = "{" embed(Inner.Expr) "}"
]=])
compare_command(0 --lr "${grammar}" "${inner}")
parse(0 " {\tab\tcd\t} " "${inner}")
parse(1 "{ ab\tcd }" "${inner}")
parse(1 "{abcd}" "${inner}")

check_grammar([=[module Long
context-free start-symbols ID
lexical syntax ID = [a-z]+
]=])
string(REPEAT "a" 10000 long_word)
parse(0 "${long_word}")
