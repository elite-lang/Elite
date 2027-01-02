template Buffer(T: Type, n: Int, initial: [T; n]) {
    struct Self { let index: Int; }
    func get(b: Self) -> T { return initial[b.index]; }
}

template Entry(T: Type, value: T) {
    struct Self { let index: Int; }
    func get(e: Self) -> T { return value; }
}

// Names used by the generator must not capture template arguments.
// Both arrays supply evidence for the same inferred type and length.
template Zip(instance: Type, n: Int, arguments: [instance; n], bodySyntax: [instance; n]) {
    struct Self { let index: Int; }
    func left(z: Self) -> instance { return arguments[z.index]; }
    func right(z: Self) -> instance { return bodySyntax[z.index]; }
}

func total(z: Zip(Int, 2, [0, 20], [0, 22])) -> Int {
    return z.left() + z.right();
}

specialize Named = Buffer([0, 2]);
func read(b: Buffer([0, 40])) -> Int { return b.get(); }

func main() -> Int {
    if (total(Zip([0, 20], [0, 22])(1)) != 42) { return 0; }
    const items = [0, 4 * 10];
    let a = Buffer(items)(1);
    let b = Buffer(Int, 2, [0, 40])(1);
    if (read(a) != read(b)) { return 0; }
    if (read(Buffer(2, items)(1)) != 40) { return 0; }
    if (!Entry(true)(0).get()) { return 0; }
    return read(a) + Named(1).get();
}
