import inference;
struct Box { let value: Int; }
operator +(a: Box, b: Box) -> Box { return Box(a.value + b.value); }
func sum(T: Type(Member(value, Int), Operator(Add)), a: T, b: T) -> Int {
    let tmp = a + b;
    return tmp.value;
}
func run(f: Fn(Int, Int)) -> Int { return f(41); }
func run(f: Fn(Bool, Bool)) -> Int { if (f(true)) { return 0; } return 42; }
func main() -> Int {
    if (run((x: _) => x + 1) != 42) { return 0; }
    if (run((x: _) => !x) != 42) { return 0; }
    return sum(Box(20), Box(22));
}
