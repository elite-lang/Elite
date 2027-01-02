func combine(T: Type, a: T, b: T) -> T {
    if (T == Int) { return a + b; }
    if (T == Float) { return a * b; }
    if (T == String) { return a + b; }
    return a;
}

func wrap(T: Type, a: T, b: T) -> T {
    return combine(T, a, b);
}

func add(x: Int, y: Int) -> Int {
    return combine(Int, x, y);
}

func main() -> Int {
    return combine(Int, 20, 22);
}
