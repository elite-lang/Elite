template Option(T: Type) {
    // A missing value stores no T, so T needs no default constructor.
    union __Payload {
        __none: Int;
        __some: T;
    }
    struct Self {
        let __present: Bool;
        let __payload: __Payload;
    }

    func someSelf(value: T) -> Self { return Self(true, __Payload(__some: value)); }
    func noneSelf() -> Self { return Self(false, __Payload(__none: 0)); }
    func isSome(x: Self) -> Bool { return x.__present; }
    func getOr(x: Self, fallback: T) -> T {
        if (!x.__present) { return fallback; }
        return x.__payload.__some;
    }

    // Internal accessor used only after testing the Result discriminant.
    func shared__payloadOf(x: Self) -> T { return x.__payload.__some; }
}
