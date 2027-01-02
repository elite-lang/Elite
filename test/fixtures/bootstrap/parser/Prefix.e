syntax Prefix
sorts E
start E
tokens Name = [a-z]
rules
  E = Name
  E.Pow = E "^" E {right}
  E.Neg = "-" E
  E.Mark = E "!"
  E.Wrap = "~" E
  E.End = E "?"
  E = "(" E ")" {bracket}
priorities
  {E.Pow} > {E.Neg}
  {E.Pow} > {E.Mark}
