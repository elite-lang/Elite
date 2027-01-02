cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/../..")
set(work "${CMAKE_CURRENT_BINARY_DIR}/grammar checks")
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
set(deps "${cases}/Base.sdf3" "${cases}/Ref.sdf3" "${cases}/Wrap.sdf3")
tree("${cases}/Both.sdf3" " ( ( r ) ) " 0 ${deps})
tree("${cases}/Both.sdf3" "(x)" 0 ${deps})
tree("${cases}/Both.sdf3" "(r)x" 1 ${deps})
tree("${cases}/Conflict.sdf3" "(r)" 1 ${deps})

file(WRITE "${work}/Atoms.sdf3" [=[module Atoms
context-free sorts Expr
lexical syntax
  LAYOUT = [\ \t\n]
  Word = [a-z]+
  Digits = [0-9]+
context-free syntax
  Expr.Identifier = Word
  Expr.IntLiteral = Digits
]=])
file(WRITE "${input}" [=[module Calls
imports Atoms
context-free sorts Program Stmt
context-free start-symbols Program
lexical syntax
  LAYOUT = [\ \t\n]
context-free syntax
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
    tree("${input}" "${CMAKE_MATCH_1}" 0 "${work}/Atoms.sdf3")
    execute_process(COMMAND "${DRIVER}" --ast "${input}" "${source}"
        OUTPUT_VARIABLE actual COMMAND_ERROR_IS_FATAL ANY)
    if(NOT actual STREQUAL expected)
        message(FATAL_ERROR "AST ${n} [${actual}] expected [${expected}]")
    endif()
endforeach()
tree("${input}" "f(1,\n);" 1 "${work}/Atoms.sdf3")

file(WRITE "${input}" [=[module Tokens
context-free start-symbols Name
lexical syntax
  Name = [a-z]+
  Name = "if" {reject}
lexical restrictions
  Name -/- [a-z]
]=])
tree("${input}" "if" 1)
tree("${input}" "iffy" 0)
file(WRITE "${input}" [=[module Pair
context-free start-symbols S
context-free sorts S
lexical syntax
  Name = [a-z]+
lexical restrictions
  Name -/- [a-z]
context-free syntax
  S.Pair = Name Name
]=])
tree("${input}" "ab" 1)
file(WRITE "${input}" [=[module Outer
imports Base
context-free start-symbols S
context-free sorts S
context-free syntax
  S.Box = "[" embed(Base.Expr) "]"
]=])
file(COPY "${cases}/Base.sdf3" DESTINATION "${work}")
tree("${input}" "[ x ]" 0 "${cases}/Base.sdf3")

file(WRITE "${input}" [=[module Operators
context-free start-symbols E
context-free sorts E
context-free syntax
  E.X = "x"
  E.Add = E "+" E {left}
  E.Mul = E "*" E {left}
  E.Pow = E "^" E {right}
  E = "(" E ")" {bracket}
context-free priorities
  {E.Pow} > {E.Mul} > {E.Add}
]=])
foreach(text IN ITEMS "x+x+x" "x^x^x" "x+x*x^x" "x^x+x" "(x+x)*x")
    tree("${input}" "${text}" 0)
endforeach()

# Run the complete, unmodified Elite grammar through both parsers and
# compare typed nodes with the C++ imploder (not just forest constructors).
function(elite text)
    tree("${root}/src/Parser/Elite.sdf3" "${text}" 0)
    execute_process(COMMAND "${DRIVER}" --ast "${root}/src/Parser/Elite.sdf3" "${source}"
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
tree("${root}/src/Parser/Elite.sdf3" "f(;" 1)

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
file(WRITE "${input}" [=[module List
context-free sorts List
context-free start-symbols List
lexical syntax
  Number = [0-9]+
  LAYOUT = [\ ]
context-free syntax
  List.Items = "[" {Number ","}+ "]"
]=])
recover("[1,2]" 0)
recover("[1 2]" 0)
recover("[1,?2,3" 0)
recover("[1,???2,3" 1)
file(WRITE "${input}" [=[module Words
context-free sorts Start X Y Z
context-free start-symbols Start
context-free syntax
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
file(WRITE "${input}" "module Root\nimports Missing\n")
link_error("unknown module Missing")
file(WRITE "${input}" "module Root\nimports Leaf\n")
file(WRITE "${work}/Leaf.sdf3" "module Leaf\nimports Root\n")
link_error("import cycle through Root" "${work}/Leaf.sdf3")
file(WRITE "${input}" "module Root\nimports Base\ncontext-free start-symbols Expr\ncontext-free syntax\n Expr.X = \"y\"\n")
link_error("duplicate constructor Base.Expr.X" "${work}/Base.sdf3")
file(WRITE "${input}" "module Root\nimports Base Leaf\ncontext-free start-symbols Expr\n")
file(WRITE "${work}/Leaf.sdf3" "module Leaf\ncontext-free sorts Expr\ncontext-free syntax\n Expr.Y = \"y\"\n")
link_error("ambiguous" "${work}/Base.sdf3" "${work}/Leaf.sdf3")
file(WRITE "${input}" "module Root\nimports Base Leaf\ncontext-free start-symbols Leaf.Expr\n")
tree("${input}" "y" 0 "${work}/Base.sdf3" "${work}/Leaf.sdf3")
elite("return [];")
elite("return a[:2][1:];")
elite("delete[] new float[n, 10];")
elite("import std.io\nimport util.math2;")
elite("// before\nreturn 3; // after\n")
