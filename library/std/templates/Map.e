template Map(K: Type, V: Type) {
    // The vector of entries is ordered by key. Keys are equivalent if neither
    // compares less than the other, matching the compiler's ordered maps.
    struct __Entry { let key: K; let value: V; }
    struct Self { let entries: std.SharedVector(__Entry); }
    func makeSelf() -> Self { return Self(std.SharedVector(__Entry)()); }
    func size(m: Self) -> Int { return size(m.entries); }
    func clear(m: Self) -> Void { clear(m.entries); }

    @private func __lower(m: Self, key: K) -> Int {
        let low = 0;
        let high = size(m);
        while (low < high) {
            let i = low + (high - low) / 2;
            if (m.entries.handle.items.state.slots[i].key < key) { low = i + 1; }
            else { high = i; }
        }
        return low;
    }
    @private func __found(m: Self, i: Int, key: K) -> Bool {
        return i < size(m) && !(key < m.entries.handle.items.state.slots[i].key);
    }
    func contains(m: Self, key: K) -> Bool { return __found(m, __lower(m, key), key); }
    func getOr(m: Self, key: K, fallback: V) -> V {
        let i = __lower(m, key);
        if (!__found(m, i, key)) { return fallback; }
        return m.entries.handle.items.state.slots[i].value;
    }
    func keyOr(m: Self, index: Int, fallback: K) -> K {
        if (index < 0 || index >= size(m)) { return fallback; }
        return m.entries.handle.items.state.slots[index].key;
    }
    func valueOr(m: Self, index: Int, fallback: V) -> V {
        if (index < 0 || index >= size(m)) { return fallback; }
        return m.entries.handle.items.state.slots[index].value;
    }
    func put(m: Self, key: K, value: V) -> Bool {
        let i = __lower(m, key);
        if (__found(m, i, key)) { return set(m.entries, i, __Entry(key, value)); }
        return insert(m.entries, i, __Entry(key, value));
    }
    func erase(m: Self, key: K) -> Bool {
        let i = __lower(m, key);
        return __found(m, i, key) && removeAt(m.entries, i);
    }
    func clone(m: Self) -> Self { return Self(clone(m.entries)); }
    func cloneWith(m: Self, copyValue: Fn(V, V)) -> Self {
        let copy = makeSelf();
        let snapshot = clone(m);
        for (let i = 0; i < size(snapshot); i++) {
            let entry = snapshot.entries.handle.items.state.slots[i];
            put(copy, entry.key, copyValue(entry.value));
        }
        return copy;
    }
}
