import inference;
func inc(n: Int, step: Int = 1) -> Int { return n + step; }
func inc(n: String) -> String { return n; }
func twice(T: Type(Integer), x: T) -> T { return x + x; }
@private func invert(b: Bool) -> Bool { return !b; }
macro flip(arg) { return invert(arg); }
macro forward(arg, unused) { return @flip(arg); }
func zero(T: Type(Integer)) -> T { return 0; }
func map(T: Type, U: Type, x: T, f: Fn(T, U)) -> U { return f(x); }
func seed(A: Type(Integer), R: Type(Integer), value: A) -> R { return 21; }
func relay(A: Type, B: Type, C: Type, f: Fn(A, B), g: Fn(B, C)) -> C {
    return g(f(42));
}
struct Pair(A: Type, B: Type) { let left: A; let right: B; }
