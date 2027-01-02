func Row(T: Type, width: Int) -> Type {
    struct Data { let items: [T; width]; }
    return Data;
}
let Two = Row(Int, 1 + 1);

template Holder(T: Type, n: Int) {
    struct Self { let data: [T; n]; }
    func last(s: Self) -> T { return s.data[n - 1]; }
    func echo(s: Self, n: Int) -> Int { return n; }
}
template Outer(T: Type, n: Int) {
    struct Self { let value: Holder(T, n); }
    func makeSelf(data: [T; n]) -> Self {
        return Self(Holder(T, n)(data));
    }
}

func read(s: Holder(Two, 1 + 1)) -> Int {
    return s.last().items[1] + s.echo(1);
}
template ByWidth(T: Type) {
    struct Self { let value: Holder(T, bitWidth(T) / 16); }
    func makeSelf(data: [T; bitWidth(T) / 16]) -> Self {
        return Self(Holder(T, bitWidth(T) / 16)(data));
    }
}

func main() -> Int {
    if (ByWidth(Int)([0, 42]).value.last() != 42) { return 0; }
    const length = 1 + 1;
    let x = Outer(Row(Int32, 2), length)([Two([0,0]), Two([0,41])]);
    return read(x.value);
}
