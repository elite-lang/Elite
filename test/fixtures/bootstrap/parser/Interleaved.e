syntax Interleaved
sorts S A B
start S
rules
  S.Left = A "!"
  S.Right = B "?"
  S.Pair = A B
  A.One = "a"
  B.One = "b"
  A.Two = "x"
  B.Two = "y"
