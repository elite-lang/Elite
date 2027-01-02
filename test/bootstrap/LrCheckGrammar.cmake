cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/../..")
set(work "${CMAKE_CURRENT_BINARY_DIR}/lr grammar checks")
file(MAKE_DIRECTORY "${work}")

function(compare path expected)
    execute_process(COMMAND "${DRIVER}" --syntax "${path}" WORKING_DIRECTORY "/"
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

file(GLOB grammars "${root}/doc/design/grammar-cases/sdf3/*.e")
list(APPEND grammars "${root}/library/oo/views.e" "${root}/library/result.e"
     "${root}/library/variant.e" "${root}/library/ownership/Ownership.e")
foreach(path IN ITEMS "${root}/src/Parser/Elite.e" ${grammars})
    compare("${path}" 0)
endforeach()

set(input "${work}/sample.e")
file(WRITE "${input}" "syntax T\r\nuse B A B\r\nsorts A B\r\ntokens ID = [a-z]+ // comment\r\nrules\r\n A.X = \"//\" ID\r\npriorities {A.X} > Other")
compare("${input}" 0)
foreach(text IN ITEMS "" "not a module" "syntax T\nlexical" "syntax T\n  unexpected"
        "syntax T\ntokens\n ID = [a-z" "syntax T\nrules\n  A = \"bad")
    file(WRITE "${input}" "${text}")
    compare("${input}" 1)
endforeach()

# Stage 0 checks declaration shapes when linking, after reading the module.
foreach(text IN ITEMS "rules\n  E.Bad missing"
        "rules\n  E.Bad = \"x\" {unknown}"
        "priorities\n  A >"
        "restrictions\n  E -/- [z-a]"
        "restrictions\n  E [a-z]")
    file(WRITE "${input}" "syntax T\nsorts E\nstart E\nrules\n E.Ok = \"ok\"\n${text}\n")
    compare("${input}" 1 --link)
endforeach()

# Compare normalized rules, repair productions and constraints, including
# synthetic sort numbering. Paths are absolute to exercise out-of-tree use.
include("${CMAKE_CURRENT_LIST_DIR}/CompareSdf.cmake")

function(link_case expected)
    compare_command("${expected}" --link-syntax ${ARGN})
endfunction()

set(elite "${root}/src/Parser/Elite.e")
link_case(0 "${elite}")
foreach(ext IN ITEMS oo/views result variant ownership/Ownership)
    link_case(0 "${root}/library/${ext}.e" "${elite}" --start Program)
endforeach()
set(cases "${root}/doc/design/grammar-cases/sdf3")
link_case(0 "${cases}/Both.e" "${cases}/Wrap.e" "${cases}/Base.e" "${cases}/Ref.e")
link_case(1 "${cases}/Both.e")
link_case(1 "${cases}/Base.e")
link_case(1 "${cases}/Base.e" "${cases}/Base.e")
link_case(1 "${cases}/Base.e" --start Unknown)

set(dep "${work}/dep.e")
file(WRITE "${dep}" "syntax D\nsorts E\nrules E.X = \"x\"\n")
file(WRITE "${input}" [=[syntax Root
use D
sorts S E
start S
tokens
  LAYOUT = [\ ]
  ID = [a-z\x80-\xff]+
  ID = "if" {reject}
  ID = "\x00" {reject}
rules
  S.List = "(" {D.E ","}* ")" ";"? {bracket}
  S.Inner = "<" embed(D.E) ">"
  S.Plus = S "+" S {left}
  S.Atom = ID
  S.Missing = {recover}
restrictions
  ID -/- [a-c]
  ID -/- [b-f]
priorities
  {D.E.X} > {S.Plus} > Low
]=])
link_case(0 "${input}" "${dep}")
link_case(1 "${input}" "${dep}" --start E)
file(WRITE "${dep}" "syntax D\nuse Root\n")
link_case(1 "${input}" "${dep}")

foreach(text IN ITEMS "rules E.X = Missing"
        "rules E.Ok = \"again\""
        "priorities {E.Unknown} > Low"
        "priorities A > B > C > A"
        "priorities A > A"
        "restrictions Missing -/- [a-z]"
        "rules E.List = {Missing \",\"}+"
        "rules E.Inner = embed(Missing)"
        "rules E.Bad = \"a\" {reject}")
    file(WRITE "${input}" "syntax T\nsorts E\nstart E\nrules E.Ok = \"ok\"\n${text}\n")
    link_case(1 "${input}")
endforeach()

foreach(text IN ITEMS "sorts Unused\nrules E = Unused"
        "rules E = E"
        "rules E = E?"
        "sorts A\nrules\n E = A*\n A =")
    file(WRITE "${input}" "syntax T\nsorts E\nstart E\n${text}\n")
    link_case(1 "${input}")
endforeach()

foreach(ext IN ITEMS examples/syntax/records/Records examples/syntax/transform/Transform
        test/fixtures/Power test/fixtures/diagnostics/trace/emit/Emit test/fixtures/overloads/Operators)
    link_case(0 "${root}/${ext}.e" "${elite}" --start Program)
endforeach()
set(math "${root}/test/fixtures/scoped/MathSyntax.e")
link_case(0 "${math}" "${root}/test/fixtures/Power.e" "${elite}" --start Program)
compare_command(0 --syntax-imports "${math}")
compare_command(1 --syntax-imports "${elite}")
foreach(text IN ITEMS "priorities A > B" "restrictions A -/- [a-z]")
    file(WRITE "${input}" "syntax Scoped\n${text}\n")
    compare_command(1 --syntax-imports "${input}")
endforeach()
foreach(text IN ITEMS [=["\x1"]=] [=[[a-\xZZ]]=] [=["\xGG"]=])
    file(WRITE "${input}" "syntax Hex\nstart ID\ntokens ID = ${text}\n")
    link_case(1 "${input}")
endforeach()
