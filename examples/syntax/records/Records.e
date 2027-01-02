syntax Records {
use Elite
bind ir Record declarations makeRecord
rules
  Stmt.Record = "record" Name "(" Type ")" "via" Name ";"
bind ir Getter module makeGetter
  Stmt.Getter = "getter" Name "." Name "as" Name ";"
}
