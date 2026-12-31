@comptime func doubleSeed(seed: Int) -> Int { return seed * 2; }

func combine(T: Type, a: T, b: T) -> T {
    if (T == Int) { return a + b; }
    return a;
}
