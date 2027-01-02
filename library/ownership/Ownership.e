syntax Ownership {
use Elite
start Program
sorts RefKeyword MutKeyword Place
restrictions
  RefKeyword -/- [a-zA-Z_0-9]
  MutKeyword -/- [a-zA-Z_0-9]
rules
  RefKeyword = "ref"
  MutKeyword = "mut"
  Type.SharedRef = RefKeyword Type
  Type.MutableRef = MutKeyword RefKeyword Type
  Place = Name
  Place.Field = Place "." Name
  Place.Element = Place "[" {Expr ","}+ "]"
  Expr.Borrow = RefKeyword Place {group Unary}
  Expr.BorrowMut = MutKeyword RefKeyword Place {group Unary}
  Stmt.MoveDecl = LetKeyword Name Annotation? ":=" Expr ";"
  Stmt.Move = Place ":=" Expr ";"
bind node Ownership.Place.Field Elite.MemberExpr
bind node Ownership.Place.Element Elite.IndexExpr
bind node Elite.Type.SharedRef Elite.RefType mode ref
bind node Elite.Type.MutableRef Elite.RefType mode mut ref
bind node Elite.Expr.Borrow Elite.UnaryExpr op ref
bind node Elite.Expr.BorrowMut Elite.UnaryExpr op mut ref
bind node Elite.Stmt.MoveDecl Elite.MoveDecl
bind node Elite.Stmt.Move Elite.MoveStmt
bind semantic ownership
}
