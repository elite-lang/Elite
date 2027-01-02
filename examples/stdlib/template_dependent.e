// Later annotations use the type and length bound by earlier arguments.
template Buffer(T: Type, n: Int, initial: [T; n]) {
    struct Self { let index: Int; }
    func get(b: Self) -> T { return initial[b.index]; }
}

func read(b: Buffer(Int, 3, [1, 2, 42])) -> Int {
    return b.get();
}

func main() -> Int {
    const n = 42;
    let b = Buffer([1, 2, n])(2);
    return read(b);
}
