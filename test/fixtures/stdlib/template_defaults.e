template Box(T: Type) {
    struct Iterator { let x: T; }
    struct Self { let it: Iterator; }
    @private func unwrap(it: Iterator) -> T { return it.x; }
    func read(b: Self) -> T { return unwrap(b.it); }
}
template Pick(T: Type) {
    struct Item { let value: T; }
    func Self(x: Item, y: U) -> U where U in Any { return y; }
}
specialize A = Box(Int);
specialize PickInt = Pick(Int);

func main() -> Int {
    let a: A = A(A.Iterator(42));
    let item = PickInt.Item(7);
    if (PickInt(item, true)) { return PickInt(item, A.read(a)); }
    return 0;
}
