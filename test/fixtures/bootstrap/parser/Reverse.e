syntax Reverse
sorts S
start S
rules
  S.Skip = "x"
  S.If = S "i"
  S.IfElse = S "e" S "i"
  S.While = S "w"
priorities
  {S.IfElse} > {S.If}
