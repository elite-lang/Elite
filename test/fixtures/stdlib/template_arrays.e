template Lookup(table: [Int; 3]) {
    struct Self { let index: Int; }
    func get(x: Self) -> Int { return table[x.index]; }
}

template Wrapper(values: [Int; 3]) {
    struct Self { let inner: Lookup(values); }
    func makeSelf(index: Int) -> Self {
        return Self(Lookup(values)(index));
    }
}

func read(x: Lookup([1, 2, 40])) -> Int { return x.get(); }

func main() -> Int {
    const items = [1, 1 + 1, 4 * 10];
    let box = Wrapper(items)(2);
    let other = Lookup([0, 2, 0])(1);
    return read(box.inner) + other.get();
}
