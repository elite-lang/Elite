syntax Statements
sorts S
start S
rules
  S.Skip = "x"
  S.If = "i" S
  S.IfElse = "i" S "e" S
  S.While = "w" S
  S.Block = "{" S "}" {bracket}
priorities
  {S.IfElse} > {S.If}
