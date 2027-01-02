template Apply(f: Fn(Int, Int)) { func Self(x: Int) -> Int { return f(x); } }
func main() -> Int {
    const offset = 7;
    const scale = 2;
    return Apply((x: Int) => (x + offset) * scale)(14);
}
