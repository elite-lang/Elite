// A constructor without a factory, a factory with reordered named arguments,
// and a higher-order function all use consecutive argument lists.
template Cell(T: Type) {
    struct Self { let value: T; }
}

template PairBox(T: Type) {
    struct Self { let first: Cell(T); let second: Cell(T); }
    func makeSelf(a: T, b: T) -> Self {
        return Self(Cell(T)(a), Cell(T)(b));
    }
}

func offset(n: Int) -> Fn(Int, Int) { return (x: Int) => n + x; }

func main() -> Int {
    let p = PairBox(Int)(b: 2, a: 40);
    if (p.first.value != 40) { return 0; }
    let nested = Cell(Cell(Int))(Cell(Int)(p.second.value));
    return offset(p.first.value)(nested.value.value);
}
