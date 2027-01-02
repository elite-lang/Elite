template Buffer(T: Type, n: Int, initial: [T; n]) {
    struct Self { let index: Int; }
    func get(b: Self) -> T { return initial[b.index]; }
}

template Entry(T: Type, value: T) {
    struct Self { let index: Int; }
    func get(e: Self) -> T { return value; }
}

specialize Named = Buffer([0, 2]);
func read(b: Buffer([0, 40])) -> Int { return b.get(); }

func main() -> Int {
    const items = [0, 4 * 10];
    let a = Buffer(items)(1);
    let b = Buffer(Int, 2, [0, 40])(1);
    if (read(a) != read(b)) { return 0; }
    if (read(Buffer(2, items)(1)) != 40) { return 0; }
    if (!Entry(true)(0).get()) { return 0; }
    return read(a) + Named(1).get();
}
