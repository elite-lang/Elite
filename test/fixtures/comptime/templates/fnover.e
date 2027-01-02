func f(x: Bool) -> Bool { return !x; }
func f(x: Int) -> Int { return x * 2; }
template Apply(fn: Fn(Int, Int)) { func Self(x: Int) -> Int { return fn(x); } }
specialize Answer = Apply(f);
func main() -> Int { return Answer(21); }
