template Result(T: Type, U: Type) {
    specialize __Value = std.Option(T);
    specialize __Error = std.Option(U);
    // Exactly one side owns a payload. Nested Option hooks handle copies and drops.
    struct Self { let __value: __Value; let __error: __Error; }

    func okSelf(value: T) -> Self { return Self(some__Value(value), none__Error()); }
    func errSelf(error: U) -> Self { return Self(none__Value(), some__Error(error)); }
    func isOk(x: Self) -> Bool { return isSome(x.__value); }
    func valueOr(x: Self, fallback: T) -> T { return getOr(x.__value, fallback); }
    func errorOr(x: Self, fallback: U) -> U { return getOr(x.__error, fallback); }
    func isError(x: Self) -> Bool { return !isOk(x); }
    func shared__failed(x: Self) -> Bool { return isError(x); }
    func shared__resultValue(x: Self) -> T { return shared__payloadOf(x.__value); }
    func shared__resultError(x: Self) -> U { return shared__payloadOf(x.__error); }
}
