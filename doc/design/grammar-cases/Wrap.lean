import Base
namespace Wrap
scoped syntax "(" ev ")" : ev
macro_rules
  | `(evalE[($v:ev)]) => `("wrap:" ++ evalE[$v:ev])
end Wrap
