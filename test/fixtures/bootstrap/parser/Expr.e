syntax Expr
sorts E Arg
start E
tokens
  LAYOUT = [\ \t\n]
  ID = [a-z]+
  ID = "if" {reject}
restrictions
  ID -/- [a-z]
rules
  E = ID
  E = "(" E ")" {bracket}
  E.Add = E "+" E {left}
  E.Mul = Arg "*" Arg {left}
  Arg = E
  E.Eq = E "=" E {non-assoc}
priorities
  {E.Mul} > {E.Add} > {E.Eq}
