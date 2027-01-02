template HashSet(K: Type) {
    struct Self { let entries: std.HashMap(K, Bool); }
    func makeSelf() -> Self { return Self(std.HashMap(K, Bool)()); }
    func size(s: Self) -> Int { return size(s.entries); }
    func capacity(s: Self) -> Int { return capacity(s.entries); }
    func reserve(s: Self, n: Int) -> Bool { return reserve(s.entries, n); }
    func clear(s: Self) -> Void { clear(s.entries); }
    func clone(s: Self) -> Self { return Self(clone(s.entries)); }
    func cloneWith(s: Self, copyKey: Fn(K, K)) -> Self {
        let out = makeSelf();
        reserve(out, size(s));
        for (let i = 0; i < size(s); i++) { add(out, copyKey(s.entries.state.slots[i].box.key)); }
        return out;
    }
    func getOr(s: Self, i: Int, fallback: K) -> K { return keyOr(s.entries, i, fallback); }
    func contains(s: Self, key: K) -> Bool { return contains(s.entries, key); }
    func add(s: Self, key: K) -> Bool {
        return !contains(s, key) && put(s.entries, key, true);
    }
    func erase(s: Self, key: K) -> Bool { return erase(s.entries, key); }

    func unionWith(a: Self, b: Self) -> Self {
        let out = clone(a);
        for (let i = 0; i < size(b); i++) { add(out, b.entries.state.slots[i].box.key); }
        return out;
    }
    func intersectWith(a: Self, b: Self) -> Self {
        let out = makeSelf();
        for (let i = 0; i < size(a); i++) {
            let key = a.entries.state.slots[i].box.key;
            if (contains(b, key)) { add(out, key); }
        }
        return out;
    }
    func differenceWith(a: Self, b: Self) -> Self {
        let out = makeSelf();
        for (let i = 0; i < size(a); i++) {
            let key = a.entries.state.slots[i].box.key;
            if (!contains(b, key)) { add(out, key); }
        }
        return out;
    }
}
