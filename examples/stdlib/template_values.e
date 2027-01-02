// Type and constant arguments determine one concrete buffer.
template Buffer(T: Type, n: Int, enabled: Bool, label: String) {
    struct Self { let data: [T; n]; }

    func width(b: Self) -> Int { return bitWidth(T); }

    func last(b: Self) -> T {
        if (enabled && label == "input") { return b.data[n - 1]; }
        return b.data[0];
    }
}

@comptime func twice(n: Int) -> Int { return n * 2; }
func element(T: Type) -> Type { return T; }

const Width = 2 + 2;
specialize Output = Buffer(Int, 2 + 2, false, "output");

func read(b: Buffer(element(Int), Width, true, "input")) -> Int {
    return b.last();
}

func main() -> Int {
    let Word = Int32;
    const half = 2;
    let b = Buffer(Word, twice(half), 1 < 2, "in" + "put")([0, 0, 0, 40]);
    if (b.width() != 32) { return 0; }
    let out = Output([2, 0, 0, 0]);
    return read(b) + out.last();
}
