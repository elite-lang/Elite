func combine(T: Type, a: T, b: T) -> T {
    if (T == Int) { return a + b; }
    if (T == Float) { return a * b; }
    if (T == String) { return a + b; }
    return a;
}

func forward(T: Type, a: T, b: T) -> T {
    return combine(T, a, b);
}
