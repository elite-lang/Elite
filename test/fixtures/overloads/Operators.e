syntax Operators {
use Elite
bind ir Dot binary <*>
bind ir Double unary %%
rules
  Expr.Dot = Expr "<*>" Expr {group Product, left}
  Expr.Double = "%%" Expr {group Unary}
}
