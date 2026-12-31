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
