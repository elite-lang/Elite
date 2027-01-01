cmake_minimum_required(VERSION 3.20)
include("${CMAKE_CURRENT_LIST_DIR}/CompareSdf.cmake")
set(root "${CMAKE_CURRENT_LIST_DIR}/..")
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
foreach(source IN ITEMS compiler/main.e compiler/parser/sglr/Sglr.e)
    compare_command(0 --parse "${elite}" "${root}/${source}" --tree)
endforeach()
file(WRITE "${input}" "2 ** 3 ** 4 + 1")
compare_command(0 --parse "${power}" "${input}" "${elite}" --start Expr --tree)
file(WRITE "${input}" "func f() -> Int { return (1 + 2; }")
compare_command(1 --parse "${elite}" "${input}")
compare_command(0 --parse "${elite}" "${input}" --recover 1)

check_grammar([=[module Expr
context-free sorts E Arg
context-free start-symbols E
lexical syntax
  LAYOUT = [\ \t\n]
  ID = [a-z]+
  ID = "if" {reject}
lexical restrictions
  ID -/- [a-z]
context-free syntax
  E = ID
  E = "(" E ")" {bracket}
  E.Add = E "+" E {left}
  E.Mul = Arg "*" Arg {left}
  Arg = E
  E.Eq = E "=" E {non-assoc}
context-free priorities
  {E.Mul} > {E.Add} > {E.Eq}
]=])
parse(0 "a + b*c*d")
parse(0 "a * (b + c)")
parse(0 "a+b+c")
parse(1 "a=b=c")
parse(1 "if")
parse(0 "iff")
parse(1 "a+\n@")
parse(0 "a*(b+c" --recover 1)

check_grammar([=[module Prefix
context-free sorts E
context-free start-symbols E
lexical syntax Name = [a-z]
context-free syntax
  E = Name
  E.Pow = E "^" E {right}
  E.Neg = "-" E
  E.Mark = E "!"
  E.Wrap = "~" E
  E.End = E "?"
  E = "(" E ")" {bracket}
context-free priorities
  {E.Pow} > {E.Neg}
  {E.Pow} > {E.Mark}
]=])
foreach(text IN ITEMS "~-a^b" "a^b!?" "a^-b" "a!^b" "(~-a)^b" "a^b^c")
    parse(0 "${text}")
endforeach()
parse(1 "~(-a)^b")

check_grammar([=[module Statements
context-free sorts S
context-free start-symbols S
context-free syntax
  S.Skip = "x"
  S.If = "i" S
  S.IfElse = "i" S "e" S
  S.While = "w" S
  S.Block = "{" S "}" {bracket}
context-free priorities
  {S.IfElse} > {S.If}
]=])
parse(0 "iwixex")
parse(0 "iw{ix}ex")
parse(0 "ixeix")

check_grammar([=[module Reverse
context-free sorts S
context-free start-symbols S
context-free syntax
  S.Skip = "x"
  S.If = S "i"
  S.IfElse = S "e" S "i"
  S.While = S "w"
context-free priorities
  {S.IfElse} > {S.If}
]=])
parse(0 "xexiwi")

check_grammar([=[module List
context-free sorts List
context-free start-symbols List
lexical syntax
  Number = [0-9]+
  LAYOUT = [\ ]
context-free syntax
  List.Items = "[" {Number ","}+ "]"
  List.Optional = "(" Number? ")"
]=])
parse(0 "[1,2]" --recover 2)
parse(0 "(    )")
parse(1 "[1,?2,3" --recover 0)
parse(1 "[1,?2,3" --recover 1)
parse(0 "[1,?2,3" --recover 2)
parse(0 "[1 2]" --recover 1)

check_grammar([=[module Words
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
parse(1 "xz")
parse(1 "x?z")
parse(0 "xz" --recover 1)
parse(0 "x?z" --recover 1)
parse(1 "xy" --recover 2)

check_grammar([=[module Shared
context-free sorts S A
context-free start-symbols S
context-free syntax
  S.Many = "!" A
  S.Dead = "!" A "?"
  S.Unique = "!xxx."
  A.Pair = A A
  A.X = "x"
]=])
parse(1 "!xxx")
parse(1 "!xxxxxxxxxx")
parse(0 "!xxx.")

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
