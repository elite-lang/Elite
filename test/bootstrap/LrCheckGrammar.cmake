cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/../..")
set(work "${CMAKE_CURRENT_BINARY_DIR}/lr grammar checks")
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

# Compare normalized rules, repair productions and constraints, including
# synthetic sort numbering. Paths are absolute to exercise out-of-tree use.
include("${CMAKE_CURRENT_LIST_DIR}/CompareSdf.cmake")

function(link_case expected)
    compare_command("${expected}" --link-sdf ${ARGN})
endfunction()

set(elite "${root}/src/Parser/Elite.sdf3")
link_case(0 "${elite}")
foreach(ext IN ITEMS oo result variant ownership/Ownership)
    link_case(0 "${root}/library/${ext}.sdf3" "${elite}" --start Program)
endforeach()
set(cases "${root}/doc/design/grammar-cases/sdf3")
link_case(0 "${cases}/Both.sdf3" "${cases}/Wrap.sdf3" "${cases}/Base.sdf3" "${cases}/Ref.sdf3")
link_case(1 "${cases}/Both.sdf3")
link_case(1 "${cases}/Base.sdf3")
link_case(1 "${cases}/Base.sdf3" "${cases}/Base.sdf3")
link_case(1 "${cases}/Base.sdf3" --start Unknown)

set(dep "${work}/dep.sdf3")
file(WRITE "${dep}" "module D\ncontext-free sorts E\ncontext-free syntax E.X = \"x\"\n")
file(WRITE "${input}" [=[module Root
imports D
context-free sorts S E
context-free start-symbols S
lexical syntax
  LAYOUT = [\ ]
  ID = [a-z\x80-\xff]+
  ID = "if" {reject}
  ID = "\x00" {reject}
context-free syntax
  S.List = "(" {D.E ","}* ")" ";"? {bracket}
  S.Inner = "<" embed(D.E) ">"
  S.Plus = S "+" S {left}
  S.Atom = ID
  S.Missing = {recover}
lexical restrictions
  ID -/- [a-c]
  ID -/- [b-f]
context-free priorities
  {D.E.X} > {S.Plus} > Low
]=])
link_case(0 "${input}" "${dep}")
link_case(1 "${input}" "${dep}" --start E)
file(WRITE "${dep}" "module D\nimports Root\n")
link_case(1 "${input}" "${dep}")

foreach(text IN ITEMS "context-free syntax E.X = Missing"
        "context-free syntax E.Ok = \"again\""
        "context-free priorities {E.Unknown} > Low"
        "context-free priorities A > B > C > A"
        "context-free priorities A > A"
        "lexical restrictions Missing -/- [a-z]"
        "context-free syntax E.List = {Missing \",\"}+"
        "context-free syntax E.Inner = embed(Missing)"
        "context-free syntax E.Bad = \"a\" {reject}")
    file(WRITE "${input}" "module T\ncontext-free sorts E\ncontext-free start-symbols E\ncontext-free syntax E.Ok = \"ok\"\n${text}\n")
    link_case(1 "${input}")
endforeach()

foreach(text IN ITEMS "context-free sorts Unused\ncontext-free syntax E = Unused"
        "context-free syntax E = E"
        "context-free syntax E = E?"
        "context-free sorts A\ncontext-free syntax\n E = A*\n A =")
    file(WRITE "${input}" "module T\ncontext-free sorts E\ncontext-free start-symbols E\n${text}\n")
    link_case(1 "${input}")
endforeach()

foreach(ext IN ITEMS examples/syntax/records/Records examples/syntax/transform/Transform
        test/fixtures/Power test/fixtures/diagnostics/trace/emit/Emit test/fixtures/overloads/Vector)
    link_case(0 "${root}/${ext}.sdf3" "${elite}" --start Program)
endforeach()
set(math "${root}/test/fixtures/scoped/MathSyntax.sdf3")
link_case(0 "${math}" "${root}/test/fixtures/Power.sdf3" "${elite}" --start Program)
compare_command(0 --sdf-imports "${math}")
compare_command(1 --sdf-imports "${elite}")
foreach(text IN ITEMS "context-free priorities A > B" "lexical restrictions A -/- [a-z]")
    file(WRITE "${input}" "module Scoped\n${text}\n")
    compare_command(1 --sdf-imports "${input}")
endforeach()
foreach(text IN ITEMS [=["\x1"]=] [=[[a-\xZZ]]=] [=["\xGG"]=])
    file(WRITE "${input}" "module Hex\ncontext-free start-symbols ID\nlexical syntax ID = ${text}\n")
    link_case(1 "${input}")
endforeach()
