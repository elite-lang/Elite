syntax library.thread {
use Elite
sorts ThreadBody ParallelExpr
tokens
  LAYOUT = [\ \t\r\n]
rules
  ThreadBody.Wrapped = Body
  ParallelExpr.Group = "parallel" ThreadBody
  Stmt.Parallel = ParallelExpr
  Init.Spawn = "=" "thread" Expr "else" ThreadBody
  Expr.Join = "join" Name
bind node Elite.Stmt.Parallel Elite.ExprStmt
bind node library.thread.ThreadBody.Wrapped Elite.EffectExpr
bind node library.thread.ParallelExpr.Group Elite.UnaryExpr op parallel
bind node Elite.Init.Spawn Elite.BinaryExpr op thread
bind node Elite.Expr.Join Elite.UnaryExpr op join
}
