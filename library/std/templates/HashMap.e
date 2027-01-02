template HashMap(K: Type, V: Type) {
    // Dense slots own boxes. Bucket chains store one-based indices, zero ends a chain.
    struct __Entry { let key: K; let value: V; let hash: Int; }
    struct __Slot { let box: *__Entry; let link: Int; }
    struct __State { let refs: Int; let used: Int; let heads: [Int;]; let slots: [__Slot;]; }
    struct Self { let state: const *__State; }

    func makeSelf() -> Self { return Self(new __State(1, 0, new Int[8], new __Slot[8])); }
    func size(m: Self) -> Int { return m.state.used; }
    func capacity(m: Self) -> Int { return len(m.state.heads); }

    func clear(m: Self) -> Void {
        let p = m.state;
        while (p.used > 0) {
            p.used -= 1;
            let oldBox = p.slots[p.used].box;
            delete oldBox;
        }
        for (let i = 0; i < len(p.heads); i++) { p.heads[i] = 0; }
    }

    lifecycle @__retain = onBindingCopied(exclusive, 0);
    lifecycle @__release = onScopeExit(exclusive, 0);
    @__retain func __share(m: Self) -> Void { m.state.refs += 1; }
    @__release func __drop(m: Self) -> Void {
        let p = m.state;
        p.refs -= 1;
        if (p.refs != 0) { return; }
        clear(m);
        let oldSlots = p.slots;
        delete[] oldSlots;
        let oldHeads = p.heads;
        delete[] oldHeads;
        delete p;
    }

    @private func __bucket(hash: Int, n: Int) -> Int {
        let i = hash % n;
        if (i < 0) { return i + n; }
        return i;
    }

    func reserve(m: Self, n: Int) -> Bool {
        if (n < 0) { return false; }
        if (n <= capacity(m)) { return true; }
        let p = m.state;
        let heads = new Int[n];
        let slots = new __Slot[n];
        for (let i = 0; i < p.used; i++) {
            let box = p.slots[i].box;
            let b = __bucket(box.hash, n);
            slots[i] = __Slot(box, heads[b]);
            heads[b] = i + 1;
        }
        let oldSlots = p.slots;
        delete[] oldSlots;
        let oldHeads = p.heads;
        delete[] oldHeads;
        p.slots = slots;
        p.heads = heads;
        return true;
    }

    @private func __find(m: Self, key: K, hash: Int) -> Int {
        let p = m.state;
        let i = p.heads[__bucket(hash, capacity(m))] - 1;
        while (i >= 0) {
            let box = p.slots[i].box;
            if (box.hash == hash && keysEqual(box.key, key)) { return i; }
            i = p.slots[i].link - 1;
        }
        return -1;
    }

    func contains(m: Self, key: K) -> Bool { return __find(m, key, hashKey(key)) >= 0; }
    func getOr(m: Self, key: K, fallback: V) -> V {
        let i = __find(m, key, hashKey(key));
        if (i < 0) { return fallback; }
        return m.state.slots[i].box.value;
    }
    func keyOr(m: Self, i: Int, fallback: K) -> K {
        if (i < 0 || i >= size(m)) { return fallback; }
        return m.state.slots[i].box.key;
    }
    // Slot indexes follow insertion order until a deletion moves the last entry.
    func valueOr(m: Self, i: Int, fallback: V) -> V {
        if (i < 0 || i >= size(m)) { return fallback; }
        return m.state.slots[i].box.value;
    }

    func put(m: Self, key: K, value: V) -> Bool {
        let p = m.state;
        let hash = hashKey(key);
        let i = __find(m, key, hash);
        if (i >= 0) {
            let old = p.slots[i].box;
            p.slots[i].box = new __Entry(key, value, hash);
            delete old;
            return true;
        }
        if (p.used == capacity(m)) {
            if (p.used > 1073741823) { return false; }
            reserve(m, p.used * 2);
        }
        let b = __bucket(hash, capacity(m));
        p.slots[p.used] = __Slot(new __Entry(key, value, hash), p.heads[b]);
        p.used += 1;
        p.heads[b] = p.used;
        return true;
    }

    // Redirect the unique link to slot i, including when i heads its bucket.
    @private func __redirect(m: Self, i: Int, replacement: Int) -> Void {
        let p = m.state;
        let b = __bucket(p.slots[i].box.hash, capacity(m));
        let current = p.heads[b] - 1;
        if (current == i) { p.heads[b] = replacement; return; }
        while (p.slots[current].link != i + 1) { current = p.slots[current].link - 1; }
        p.slots[current].link = replacement;
    }

    @private func __retarget(m: Self, from: Int, to: Int) -> Void {
        let p = m.state;
        for (let b = 0; b < len(p.heads); b++) {
            if (p.heads[b] == from) { p.heads[b] = to; }
        }
        for (let i = 0; i < p.used; i++) {
            if (p.slots[i].link == from) { p.slots[i].link = to; }
        }
    }

    // Close the gap by shifting later slots down, so earlier indexes stay valid.
    func erase(m: Self, key: K) -> Bool {
        let i = __find(m, key, hashKey(key));
        if (i < 0) { return false; }
        let p = m.state;
        __redirect(m, i, p.slots[i].link);
        let old = p.slots[i].box;
        for (let j = i + 1; j < p.used; j++) {
            p.slots[j - 1] = p.slots[j];
            __retarget(m, j + 1, j);
        }
        p.used -= 1;
        delete old;
        return true;
    }

    func clone(m: Self) -> Self {
        let copy = makeSelf();
        reserve(copy, size(m));
        for (let i = 0; i < size(m); i++) {
            let box = m.state.slots[i].box;
            put(copy, box.key, box.value);
        }
        return copy;
    }

    func cloneWith(m: Self, copyValue: Fn(V, V)) -> Self {
        let snapshot = clone(m);
        let copy = makeSelf();
        reserve(copy, size(snapshot));
        for (let i = 0; i < size(snapshot); i++) {
            let box = snapshot.state.slots[i].box;
            put(copy, box.key, copyValue(box.value));
        }
        return copy;
    }
}
