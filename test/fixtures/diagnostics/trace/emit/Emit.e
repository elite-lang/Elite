syntax Emit {
use Elite
bind ir Emit declarations makeBad
rules
  Stmt.Emit = "emit" Name ";"
}
