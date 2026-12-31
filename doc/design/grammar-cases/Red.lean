import Base
namespace Red
scoped syntax (name := redRule) "r" : ev
macro_rules
  | `(evalE[r]) => `("red")
end Red
