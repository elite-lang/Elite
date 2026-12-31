import Base
namespace Ref
scoped syntax (name := refRule) "r" : ev
macro_rules
  | `(evalE[r]) => `("ref")
end Ref
