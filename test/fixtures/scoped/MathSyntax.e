syntax MathSyntax {
use Power
bind ir Twice call twice
rules
  Expr.Twice = "twice!" "(" Expr ")" {group Call}
}
