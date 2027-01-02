cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/../..")
set(work "${CMAKE_CURRENT_BINARY_DIR}/grammar checks")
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

# Compare the linked parse forest against Stage 0, including rejection offsets.
set(source "${work}/input.e")
function(tree grammar text expected)
    file(WRITE "${source}" "${text}")
    execute_process(COMMAND "${DRIVER}" --tree "${grammar}" "${source}" WORKING_DIRECTORY "/"
        RESULT_VARIABLE status OUTPUT_VARIABLE out ERROR_VARIABLE err)
    execute_process(COMMAND "${REFERENCE}" --tree "${grammar}" "${source}" ${ARGN}
        RESULT_VARIABLE refStatus OUTPUT_VARIABLE ref ERROR_VARIABLE reason)
    if(reason MATCHES "^unexpected ([0-9]+)")
        string(SUBSTRING "${text}" 0 ${CMAKE_MATCH_1} prefix)
        string(REGEX REPLACE "[^\n]" "" breaks "${prefix}")
        string(LENGTH "${breaks}" line)
        math(EXPR line "${line}+1")
        string(REGEX REPLACE "^.*\n" "" tail "${prefix}")
        string(LENGTH "${tail}" col)
        math(EXPR col "${col}+1")
        set(reason "${source}:${line}:${col}: unexpected input\n")
    elseif(reason STREQUAL "ambiguous input\n")
        string(REGEX REPLACE "^.*:[0-9]+:[0-9]+: " "" err "${err}")
    endif()
    if(NOT status STREQUAL expected OR NOT refStatus STREQUAL expected
       OR NOT out STREQUAL ref OR NOT err STREQUAL reason)
        message(FATAL_ERROR "${grammar} [${text}] driver ${status} [${out}] ${err} Stage 0 ${refStatus} [${ref}] ${reason}")
    endif()
endfunction()

set(cases "${root}/doc/design/grammar-cases/sdf3")
set(deps "${cases}/Base.e" "${cases}/Ref.e" "${cases}/Wrap.e")
tree("${cases}/Both.e" " ( ( r ) ) " 0 ${deps})
tree("${cases}/Both.e" "(x)" 0 ${deps})
tree("${cases}/Both.e" "(r)x" 1 ${deps})
tree("${cases}/Conflict.e" "(r)" 1 ${deps})

file(WRITE "${work}/Atoms.e" [=[syntax Atoms
sorts Expr
tokens
  LAYOUT = [\ \t\n]
  Word = [a-z]+
  Digits = [0-9]+
rules
  Expr.Identifier = Word
  Expr.IntLiteral = Digits
]=])
file(WRITE "${input}" [=[syntax Calls
use Atoms
sorts Program Stmt
start Program
tokens
  LAYOUT = [\ \t\n]
rules
  Program.Program = Stmt+
  Stmt.ExprStmt = Expr ";"
  Stmt.ReturnStmt = "return" Expr ";"
  Atoms.Expr.CallExpr = Expr "(" {Expr ","}* ")"
]=])
file(READ "${root}/test/golden/access.golden" golden)
foreach(n 1 2)
    string(REGEX MATCH "<<< ${n}\n([^\n]+)\n>>> ast ${n}\n([^\n]+)" match "${golden}")
    if(NOT match)
        message(FATAL_ERROR "Missing access case ${n}")
    endif()
    set(expected "${CMAKE_MATCH_2}\n")
    tree("${input}" "${CMAKE_MATCH_1}" 0 "${work}/Atoms.e")
    execute_process(COMMAND "${DRIVER}" --ast "${input}" "${source}"
        OUTPUT_VARIABLE actual COMMAND_ERROR_IS_FATAL ANY)
    if(NOT actual STREQUAL expected)
        message(FATAL_ERROR "AST ${n} [${actual}] expected [${expected}]")
    endif()
endforeach()
tree("${input}" "f(1,\n);" 1 "${work}/Atoms.e")

file(WRITE "${input}" [=[syntax Tokens
start Name
tokens
  Name = [a-z]+
  Name = "if" {reject}
restrictions
  Name -/- [a-z]
]=])
tree("${input}" "if" 1)
tree("${input}" "iffy" 0)
file(WRITE "${input}" [=[syntax Pair
start S
sorts S
tokens
  Name = [a-z]+
restrictions
  Name -/- [a-z]
rules
  S.Pair = Name Name
]=])
tree("${input}" "ab" 1)
file(WRITE "${input}" [=[syntax Outer
use Base
start S
sorts S
rules
  S.Box = "[" embed(Base.Expr) "]"
]=])
file(COPY "${cases}/Base.e" DESTINATION "${work}")
tree("${input}" "[ x ]" 0 "${cases}/Base.e")

file(WRITE "${input}" [=[syntax Operators
start E
sorts E
rules
  E.X = "x"
  E.Add = E "+" E {left}
  E.Mul = E "*" E {left}
  E.Pow = E "^" E {right}
  E = "(" E ")" {bracket}
priorities
  {E.Pow} > {E.Mul} > {E.Add}
]=])
foreach(text IN ITEMS "x+x+x" "x^x^x" "x+x*x^x" "x^x+x" "(x+x)*x")
    tree("${input}" "${text}" 0)
endforeach()

# Run the complete, unmodified Elite grammar through both parsers and
# compare typed nodes with the C++ imploder (not just forest constructors).
function(elite text)
    tree("${root}/src/Parser/Elite.e" "${text}" 0)
    execute_process(COMMAND "${DRIVER}" --ast "${root}/src/Parser/Elite.e" "${source}"
        OUTPUT_VARIABLE actual COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${REFERENCE}" --ast "${source}"
        OUTPUT_VARIABLE expected COMMAND_ERROR_IS_FATAL ANY)
    if(NOT actual STREQUAL expected)
        message(FATAL_ERROR "[${text}] AST [${actual}] Stage 0 [${expected}]")
    endif()
endfunction()
file(READ "${root}/compiler/main.e" main)
elite("${main}")
elite("func inc(x: Int) -> Int { return x+1; }")
elite("let x = 1 + 2 * 3;")
elite("return f(1, 2, 3);")
elite("return (2 + 3) * 4;")
elite("return -1;")
elite("return 2147483648;")
elite("return 9223372036854775808;")
elite([=[return "hi\n";]=])
tree("${root}/src/Parser/Elite.e" "f(;" 1)

function(recover text expected)
    file(WRITE "${source}" "${text}")
    execute_process(COMMAND "${DRIVER}" --recover "${input}" "${source}"
        RESULT_VARIABLE status OUTPUT_VARIABLE actual ERROR_VARIABLE diagnostic)
    execute_process(COMMAND "${REFERENCE}" --recover "${input}" "${source}"
        RESULT_VARIABLE refStatus OUTPUT_VARIABLE reference)
    if(NOT status STREQUAL expected OR NOT refStatus STREQUAL expected OR NOT actual STREQUAL reference)
        message(FATAL_ERROR "Repair [${text}] driver ${status} [${actual}] ${diagnostic} Stage 0 ${refStatus} [${reference}]")
    endif()
    # A repair must not change strict acceptance or failure location.
    if(NOT actual STREQUAL "accepted\n")
        tree("${input}" "${text}" 1)
    endif()
endfunction()
file(WRITE "${input}" [=[syntax List
sorts List
start List
tokens
  Number = [0-9]+
  LAYOUT = [\ ]
rules
  List.Items = "[" {Number ","}+ "]"
]=])
recover("[1,2]" 0)
recover("[1 2]" 0)
recover("[1,?2,3" 0)
recover("[1,???2,3" 1)
file(WRITE "${input}" [=[syntax Words
sorts Start X Y Z
start Start
rules
  Start.Start = X Y Z
  X.X = "x"
  Y.Y = "y"
  Y.INSERTION = {recover}
  Y.WATER = "?" {recover}
  Z.Z = "z"
]=])
recover("xz" 0)
recover("x?z" 0)

function(link_error reason)
    execute_process(COMMAND "${DRIVER}" --tree "${input}" "${source}"
        RESULT_VARIABLE status OUTPUT_VARIABLE actual ERROR_VARIABLE diagnostic)
    execute_process(COMMAND "${REFERENCE}" --tree "${input}" "${source}" ${ARGN}
        RESULT_VARIABLE refStatus OUTPUT_VARIABLE reference ERROR_VARIABLE refError)
    if(NOT status STREQUAL "1" OR NOT refStatus STREQUAL "1" OR NOT actual STREQUAL ""
       OR NOT reference STREQUAL "" OR NOT diagnostic MATCHES "${reason}" OR NOT refError MATCHES "${reason}")
        message(FATAL_ERROR "Expected ${reason}, driver ${status} ${diagnostic} Stage 0 ${refStatus} ${refError}")
    endif()
endfunction()
file(WRITE "${input}" "syntax Root\nuse Missing\n")
link_error("unknown module Missing")
file(WRITE "${input}" "syntax Root\nuse Leaf\n")
file(WRITE "${work}/Leaf.e" "syntax Leaf\nuse Root\n")
link_error("import cycle through Root" "${work}/Leaf.e")
file(WRITE "${input}" "syntax Root\nuse Base\nstart Expr\nrules\n Expr.X = \"y\"\n")
link_error("duplicate constructor Base.Expr.X" "${work}/Base.e")
file(WRITE "${input}" "syntax Root\nuse Base Leaf\nstart Expr\n")
file(WRITE "${work}/Leaf.e" "syntax Leaf\nsorts Expr\nrules\n Expr.Y = \"y\"\n")
link_error("ambiguous" "${work}/Base.e" "${work}/Leaf.e")
file(WRITE "${input}" "syntax Root\nuse Base Leaf\nstart Leaf.Expr\n")
tree("${input}" "y" 0 "${work}/Base.e" "${work}/Leaf.e")
elite("return [];")
elite("return a[:2][1:];")
elite("delete[] new float[n, 10];")
elite("import std.io\nimport util.math2;")
elite("// before\nreturn 3; // after\n")
