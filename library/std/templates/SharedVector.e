template SharedVector(T: Type) {
    // A shared handle for graphs whose records are edited through aliases.
    // The last handle drops the single owning vector, including its live prefix.
    struct __Handle { let refs: Int; let items: std.Vector(T); }
    struct Self { let handle: const *__Handle; }
    func makeSelf() -> Self { return Self(new __Handle(1, std.Vector(T)())); }
    lifecycle @__retain = onBindingCopied(exclusive, 0);
    lifecycle @__release = onScopeExit(exclusive, 0);
    @__retain func __share(v: Self) -> Void { v.handle.refs += 1; }
    @__release func __drop(v: Self) -> Void {
        let p = v.handle;
        p.refs -= 1;
        if (p.refs == 0) { delete p; }
    }

    func size(v: Self) -> Int { return size(v.handle.items); }
    func clear(v: Self) -> Void { clear(v.handle.items); }
    func clone(v: Self) -> Self { return Self(new __Handle(1, clone(v.handle.items))); }
    func push(v: Self, value: T) -> Bool { return push(v.handle.items, value); }
    func pop(v: Self) -> Bool { return pop(v.handle.items); }
    func insert(v: Self, i: Int, value: T) -> Bool { return insert(v.handle.items, i, value); }
    func set(v: Self, i: Int, value: T) -> Bool { return set(v.handle.items, i, value); }
    func getOr(v: Self, i: Int, fallback: T) -> T { return getOr(v.handle.items, i, fallback); }
    func removeAt(v: Self, i: Int) -> Bool { return removeAt(v.handle.items, i); }
    func sortBy(v: Self, less: Fn(T, T, Bool)) -> Void { sortBy(v.handle.items, less); }
}
