syntax Transform {
use Elite
bind ir TakeTwo macro takeTwo
rules
  Expr.TakeTwo = "takeTwo!" "(" Expr ")" {group Call}
bind ir TrimCalls macro trimCalls
  Expr.TrimCalls = "trimCalls!" "(" Expr ")" {group Call}
}
