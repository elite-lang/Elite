declare_syntax_cat ev
syntax "x" : ev
syntax "evalE[" ev "]" : term
macro_rules
  | `(evalE[x]) => `("x")
