cmake_minimum_required(VERSION 3.20)
include("${CMAKE_CURRENT_LIST_DIR}/CompareSdf.cmake")
set(root "${CMAKE_CURRENT_LIST_DIR}/../..")
set(work "${CMAKE_CURRENT_BINARY_DIR}/parser checks")
file(MAKE_DIRECTORY "${work}")
set(grammar "${work}/grammar.e")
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
set(elite "${root}/src/Parser/Elite.e")
set(power "${root}/test/fixtures/Power.e")
compare_command(0 --lr "${elite}")
compare_command(0 --lr "${power}" "${elite}")
foreach(source IN ITEMS compiler/main.e compiler/parser/grammar/Reader.e compiler/parser/sglr/Sglr.e)
    compare_command(0 --parse "${elite}" "${root}/${source}" --tree)
endforeach()
# Exercise a language change without replacing the running compiler.
# The same driver must parse the revised reader only under the revised grammar.
file(READ "${elite}" original)
string(REPLACE [=["func"]=] [=["fn"]=] revised "${original}")
file(WRITE "${work}/Next.e" "${revised}")
file(READ "${root}/compiler/parser/grammar/Reader.e" reader)
string(REPLACE "func " "fn " revisedReader "${reader}")
file(WRITE "${work}/NextReader.e" "${revisedReader}")
compare_command(1 --parse "${elite}" "${work}/NextReader.e")
compare_command(0 --parse "${work}/Next.e" "${work}/NextReader.e" --tree)

file(WRITE "${input}" "2 ** 3 ** 4 + 1")
compare_command(0 --parse "${power}" "${input}" "${elite}" --start Expr --tree)
file(WRITE "${input}" "func f() -> Int { return (1 + 2; }")
compare_command(1 --parse "${elite}" "${input}")
compare_command(0 --parse "${elite}" "${input}" --recover 1)

include("${CMAKE_CURRENT_LIST_DIR}/Golden.cmake")
function(run_case id text expected)
    # Remove only the golden line terminator. EOF is significant for recovery.
    string(REGEX REPLACE "\n$" "" text "${text}")
    set(grammar "${CMAKE_CURRENT_LIST_DIR}/../fixtures/bootstrap/parser/${group}.e")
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
set(deps "${cases}/Base.e" "${cases}/Wrap.e" "${cases}/Ref.e")
file(WRITE "${input}" "( r )")
compare_command(0 --parse "${cases}/Both.e" "${input}" ${deps} --tree)
compare_command(1 --parse "${cases}/Conflict.e" "${input}" ${deps} --tree)

# Exclude one interpretation before packing, even when another extension
# accepts the same bytes. Repeat a module to exercise disjoint ranges.
compare_command(0 --parse "${cases}/Conflict.e" "${input}" ${deps} --tree --scope Ref 0 1)
compare_command(1 --parse "${cases}/Conflict.e" "${input}" ${deps} --tree --scope Ref 0 1 --scope Ref 2 3)
compare_command(1 --parse "${cases}/Both.e" "${input}" ${deps} --scope Ref 0 1)

# Whitespace belongs to the embedded language on both inner boundaries.
set(inner "${work}/inner.e")
file(WRITE "${inner}" [=[syntax Inner
sorts Expr
tokens
  LAYOUT = [\t]
  ID = [a-z]+
restrictions
  ID -/- [a-z]
rules
  Expr.Pair = ID ID
]=])
file(WRITE "${grammar}" [=[syntax Outer
use Inner
sorts Expr
start Outer.Expr
tokens LAYOUT = [\ ]
rules
  Outer.Expr.Wrap = "{" embed(Inner.Expr) "}"
]=])
compare_command(0 --lr "${grammar}" "${inner}")
parse(0 " {\tab\tcd\t} " "${inner}")
parse(1 "{ ab\tcd }" "${inner}")
parse(1 "{abcd}" "${inner}")

# Nullable reductions add predecessors while other paths are traversing
# the same frontier. Exercise both unique trees and shared alternatives.
check_grammar([=[syntax Nullable
sorts S A
start S
rules
  S.Many = A A A A A A A A
  A.Empty =
  A.X = "x"
]=])
parse(0 "")
parse(1 "xxx")
parse(0 "xxxxxxxx")

check_grammar([=[syntax Long
start ID
tokens ID = [a-z]+
]=])
string(REPEAT "a" 10000 long_word)
parse(0 "${long_word}")
