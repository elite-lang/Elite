template Inner(n: Int) { func Self() -> Int { return n; } }
template Outer(m: Int) { func Self() -> Int { return Inner(m)(); } }
specialize Answer = Outer(42);
func main() -> Int { return Answer(); }
