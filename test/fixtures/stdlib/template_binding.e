// Caller type names and supplied arguments must survive both name rewriting
// and substitution of the remaining parameters.
struct Caller__Self { let value: Int; }
struct U { let value: Int; }

template Two(T: Type, U: Type) {
    struct __Fields { let first: T; let second: U; }
    struct Self { let fields: __Fields; }
    func makeSelf(a: T, b: U) -> Self { return Self(__Fields(a, b)); }
    func labelSelf() -> String { return "__Fields Self T"; }
    func readSelf(s: Self, T: Int) -> Int {
        return s.fields.first.value + T;
    }
}

specialize Left = Two(U, Caller__Self);
specialize Right = Two(Caller__Self, U);

func main() -> Int {
    if (labelLeft() != "__Fields Self T") { return 0; }
    let a = makeLeft(U(19), Caller__Self(0));
    let b = makeRight(Caller__Self(21), U(0));
    return readLeft(a, 1) + readRight(b, 1);
}
