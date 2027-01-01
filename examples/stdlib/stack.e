// A library-defined generic stack, including its storage and operations.
template Stack(T: Type) {
    specialize __Storage = std.Vector(T);
    struct Self { let items: __Storage; }
    func makeSelf() -> Self { return Self(make__Storage()); }
    func push(s: Self, value: T) -> Bool { return push(s.items, value); }
    func topOr(s: Self, fallback: T) -> T {
        return getOr(s.items, size(s.items) - 1, fallback);
    }
}
