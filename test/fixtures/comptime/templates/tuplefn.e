func twice(x: Int) -> Int { return x * 2; }
template Box(p: Tuple(Int, Fn(Int, Int))) { func Self() -> Int { return p[1](p[0]); } }
specialize Answer = Box(Tuple(21, twice));
func main() -> Int { return Answer(); }
