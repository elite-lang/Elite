template Deque(T: Type) {
    // Only occupied slots own boxes. Growth linearizes the ring without copying T.
    import std.records;
    specialize __Box = ElementBox(T);
    specialize __Slot = ElementSlot(__Box);
    struct __State { let refs: Int; let head: Int; let used: Int; let slots: [__Slot;]; }
    struct Self { let state: const *__State; }

    func makeSelf() -> Self { return Self(new __State(1, 0, 0, new __Slot[4])); }
    func size(q: Self) -> Int { return q.state.used; }
    func capacity(q: Self) -> Int { return len(q.state.slots); }

    @private func __index(q: Self, i: Int) -> Int {
        let tail = capacity(q) - q.state.head;
        if (i >= tail) { return i - tail; }
        return q.state.head + i;
    }

    func reserve(q: Self, n: Int) -> Bool {
        if (n < 0) { return false; }
        if (n <= capacity(q)) { return true; }
        let p = q.state;
        let next = new __Slot[n];
        for (let i = 0; i < p.used; i++) { next[i] = p.slots[__index(q, i)]; }
        let oldSlots = p.slots;
        delete[] oldSlots;
        p.slots = next;
        p.head = 0;
        return true;
    }

    @private func __room(q: Self) -> Bool {
        if (size(q) < capacity(q)) { return true; }
        if (size(q) > 1073741823) { return false; }
        return reserve(q, size(q) * 2);
    }

    func pushFront(q: Self, value: T) -> Bool {
        if (!__room(q)) { return false; }
        let p = q.state;
        if (p.head == 0) { p.head = capacity(q); }
        p.head -= 1;
        p.slots[p.head] = __Slot(new __Box(value));
        p.used += 1;
        return true;
    }

    func pushBack(q: Self, value: T) -> Bool {
        if (!__room(q)) { return false; }
        let p = q.state;
        p.slots[__index(q, p.used)] = __Slot(new __Box(value));
        p.used += 1;
        return true;
    }

    func getOr(q: Self, i: Int, fallback: T) -> T {
        if (i < 0 || i >= size(q)) { return fallback; }
        return q.state.slots[__index(q, i)].box.value;
    }
    func frontOr(q: Self, fallback: T) -> T { return getOr(q, 0, fallback); }
    func backOr(q: Self, fallback: T) -> T { return getOr(q, size(q) - 1, fallback); }

    func set(q: Self, i: Int, value: T) -> Bool {
        if (i < 0 || i >= size(q)) { return false; }
        let slot = __index(q, i);
        let old = q.state.slots[slot].box;
        q.state.slots[slot] = __Slot(new __Box(value));
        delete old;
        return true;
    }

    func popFront(q: Self) -> Bool {
        let p = q.state;
        if (p.used == 0) { return false; }
        let oldBox = p.slots[p.head].box;
        delete oldBox;
        p.head = __index(q, 1);
        p.used -= 1;
        return true;
    }
    func popBack(q: Self) -> Bool {
        let p = q.state;
        if (p.used == 0) { return false; }
        p.used -= 1;
        let oldBox = p.slots[__index(q, p.used)].box;
        delete oldBox;
        return true;
    }
    func clear(q: Self) -> Void {
        while (size(q) > 0) { popBack(q); }
        q.state.head = 0;
    }
    func clone(q: Self) -> Self {
        let copy = makeSelf();
        reserve(copy, size(q));
        for (let i = 0; i < size(q); i++) { pushBack(copy, q.state.slots[__index(q, i)].box.value); }
        return copy;
    }

    func cloneWith(q: Self, copyValue: Fn(T, T)) -> Self {
        let snapshot = clone(q);
        let copy = makeSelf();
        reserve(copy, size(snapshot));
        for (let i = 0; i < size(snapshot); i++) {
            pushBack(copy, copyValue(snapshot.state.slots[__index(snapshot, i)].box.value));
        }
        return copy;
    }

    lifecycle @__retain = onBindingCopied(exclusive, 0);
    lifecycle @__release = onScopeExit(exclusive, 0);
    @__retain func __share(q: Self) -> Void { q.state.refs += 1; }
    @__release func __drop(q: Self) -> Void {
        let p = q.state;
        p.refs -= 1;
        if (p.refs != 0) { return; }
        clear(q);
        let oldSlots = p.slots;
        delete[] oldSlots;
        delete p;
    }
}
