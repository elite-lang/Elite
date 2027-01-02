syntax library.result {
use Elite
tokens
  LAYOUT = [\ \t\r\n]
rules
  Init.Propagate = "=" Expr "?"
bind node Elite.Init.Propagate Elite.PostfixExpr op ?
}
