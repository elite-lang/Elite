template Entry(T: Type, value: T) {
    struct Self { let index: Int; }
    func get(x: Self) -> T { return value; }
}

template Row(T: Type, n: Int, data: [T; n + 1]) {
    struct Self { let index: Int; }
    func get(x: Self) -> T { return Entry(T, data[n])(x.index).get(); }
}

func main() -> Int {
    let b = Row(Int, 1, [0, 42])(0);
    return b.get();
}
