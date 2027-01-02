syntax Power {
bind ir Pow binary **
use Elite
start Program
rules
  Expr.Pow = Expr "**" Expr {group Power, right}
}
