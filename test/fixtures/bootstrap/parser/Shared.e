syntax Shared
sorts S A
start S
rules
  S.Many = "!" A
  S.Dead = "!" A "?"
  S.Unique = "!xxx."
  A.Pair = A A
  A.X = "x"
