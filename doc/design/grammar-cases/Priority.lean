namespace First
scoped syntax (name := first) "probe!" : term
macro_rules | `(probe!) => `("ref")
end First
namespace Second
scoped syntax (name := second) (priority := high) "probe!" : term
macro_rules | `(probe!) => `("red")
end Second
open scoped First Second
#eval probe!
