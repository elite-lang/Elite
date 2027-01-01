template HashSet(K: Type) {
    specialize __Storage = std.HashMap(K, Bool);
    struct Self { let entries: __Storage; }
    func makeSelf() -> Self { return Self(make__Storage()); }
    func size(s: Self) -> Int { return size(s.entries); }
    func capacity(s: Self) -> Int { return capacity(s.entries); }
    func reserve(s: Self, n: Int) -> Bool { return reserve(s.entries, n); }
    func clear(s: Self) -> Void { clear(s.entries); }
    func clone(s: Self) -> Self { return Self(clone(s.entries)); }
    func getOr(s: Self, i: Int, fallback: K) -> K { return keyOr(s.entries, i, fallback); }
    func contains(s: Self, key: K) -> Bool { return contains(s.entries, key); }
    func add(s: Self, key: K) -> Bool {
        return !contains(s, key) && put(s.entries, key, true);
    }
    func erase(s: Self, key: K) -> Bool { return erase(s.entries, key); }
}
