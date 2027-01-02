template Result(T: Type, U: Type) {
    // Exactly one side owns a payload. The unused alternative stays inactive.
    union __Payload {
        __value: T;
        __error: U;
    }
    struct Self {
        let __ok: Bool;
        let __payload: __Payload;
    }

    func okSelf(value: T) -> Self { return Self(true, __Payload(__value: value)); }
    func errSelf(error: U) -> Self { return Self(false, __Payload(__error: error)); }
    func isOk(x: Self) -> Bool { return x.__ok; }
    func valueOr(x: Self, fallback: T) -> T {
        if (!x.__ok) { return fallback; }
        return x.__payload.__value;
    }
    func errorOr(x: Self, fallback: U) -> U {
        if (x.__ok) { return fallback; }
        return x.__payload.__error;
    }
    func isError(x: Self) -> Bool { return !isOk(x); }
    func shared__failed(x: Self) -> Bool { return isError(x); }
    func shared__resultValue(x: Self) -> T { return x.__payload.__value; }
    func shared__resultError(x: Self) -> U { return x.__payload.__error; }
}
