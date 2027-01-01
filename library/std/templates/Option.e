template Option(T: Type) {
    // A missing value has no payload, so T needs no default constructor.
    struct __Payload { let refs: Int; let value: T; }
    struct Self { let __ptr: const *__Payload; }

    func someSelf(value: T) -> Self { return Self(new __Payload(1, value)); }
    func noneSelf() -> Self { return Self(null); }
    func isSome(x: Self) -> Bool { return x.__ptr != null; }
    func getOr(x: Self, fallback: T) -> T {
        if (x.__ptr == null) { return fallback; }
        return x.__ptr.value;
    }

    lifecycle @__retain = onBindingCopied(exclusive, 0);
    lifecycle @__release = onScopeExit(exclusive, 0);

    @__retain func __share(x: Self) -> Void {
        if (x.__ptr != null) { x.__ptr.refs += 1; }
    }

    @__release func __drop(x: Self) -> Void {
        let p = x.__ptr;
        if (p == null) { return; }
        p.refs -= 1;
        if (p.refs != 0) { return; }
        delete p;
    }

    // Internal accessor used only after testing the Result discriminant.
    func shared__payloadOf(x: Self) -> T { return x.__ptr.value; }
}
