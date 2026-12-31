import inference;

func add(T: Type(Numeric), a: T, b: T) -> T { return a + b; }
func first(T: Type, U: Type, a: T, b: U) -> T { return a; }
func pick(T: Type, x: T) -> Int { return 1; }
func pick(T: Type(Integer), x: T) -> Int { return 2; }
func pick(x: Int) -> Int { return 3; }
func down(T: Type(Integer), n: T) -> T {
    if (n == 0) { return n; }
    return down(n - 1);
}

func applyTo(T: Type, U: Type, f: Fn(T, U), x: T) -> U { return f(x); }
func keep(T: Type, value: T) -> Fn(T, T) { return (ignored: T) => value; }
func compose(T: Type, U: Type, V: Type, f: Fn(T, U), g: Fn(U, V)) -> Fn(T, V) {
    return (x: T) => g(f(x));
}
func invokeFactory(T: Type, U: Type, factory: Fn(T, Fn(T, U)), x: T) -> U {
    let f = factory(x);
    return f(x);
}
func head(T: Type, xs: [T; 2]) -> T { return xs[0]; }
func readPtr(T: Type, p: *T) -> T { return *p; }
func usePair(T: Type, f: Fn([T; 2], T), x: T) -> T {
    let pair: [T; 2] = [x, x];
    return f(pair);
}

func zero(T: Type(Integer)) -> T { return 0; }
func identity(T: Type, x: T) -> T { return x; }
func apply(f: Fn(Int, Int), x: Int) -> Int { return f(x); }
func apply(f: Fn(Bool, Bool), x: Bool) -> Bool { return f(x); }
func take(x: Int16) -> Int { return x; }
func take(x: Bool) -> Int { return 0; }
