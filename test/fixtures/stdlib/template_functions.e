// The function is selected when specializing, but it consumes runtime values.
const offset = 2;
func identity(x: T) -> T where T in Any { return x; }

template Apply(f: Fn(Int, Int)) {
    func Self(x: Int) -> Int { return f(x); }
}
specialize Keep = Apply(identity);
specialize Add = Apply(((x: Int) => x + offset));

func main() -> Int {
    return Keep(Add(40));
}
