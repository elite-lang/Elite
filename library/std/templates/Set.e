template Set(K: Type) {
    struct Self { let entries: std.SharedVector(K); }
    func makeSelf() -> Self { return Self(std.SharedVector(K)()); }
    func size(s: Self) -> Int { return size(s.entries); }
    func clear(s: Self) -> Void { clear(s.entries); }
    func clone(s: Self) -> Self { return Self(clone(s.entries)); }
    func getOr(s: Self, index: Int, fallback: K) -> K { return getOr(s.entries, index, fallback); }

    @private func __lower(s: Self, key: K) -> Int {
        let low = 0;
        let high = size(s);
        while (low < high) {
            let i = low + (high - low) / 2;
            if (s.entries.handle.items.state.slots[i] < key) { low = i + 1; }
            else { high = i; }
        }
        return low;
    }
    @private func __found(s: Self, i: Int, key: K) -> Bool {
        return i < size(s) && !(key < s.entries.handle.items.state.slots[i]);
    }
    func contains(s: Self, key: K) -> Bool { return __found(s, __lower(s, key), key); }
    func add(s: Self, key: K) -> Bool {
        let i = __lower(s, key);
        return !__found(s, i, key) && insert(s.entries, i, key);
    }
    func erase(s: Self, key: K) -> Bool {
        let i = __lower(s, key);
        return __found(s, i, key) && removeAt(s.entries, i);
    }

    func unionWith(a: Self, b: Self) -> Self {
        let out = clone(a);
        for (let i = 0; i < size(b); i++) { add(out, b.entries.handle.items.state.slots[i]); }
        return out;
    }

    func intersectWith(a: Self, b: Self) -> Self {
        let out = makeSelf();
        for (let i = 0; i < size(a); i++) {
            let key = a.entries.handle.items.state.slots[i];
            if (contains(b, key)) { add(out, key); }
        }
        return out;
    }

    func differenceWith(a: Self, b: Self) -> Self {
        let out = makeSelf();
        for (let i = 0; i < size(a); i++) {
            let key = a.entries.handle.items.state.slots[i];
            if (!contains(b, key)) { add(out, key); }
        }
        return out;
    }
}
