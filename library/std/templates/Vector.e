template Vector(T: Type) {
    // An occupied slot owns one box. Shifting or growing moves only its pointer.
    // Deleting the box runs the element's normal Elite lifecycle hooks.
    import std.records;
    specialize __Box = ElementBox(T);
    specialize __Slot = ElementSlot(__Box);
    struct __State { let refs: Int; let used: Int; let slots: [__Slot;]; }
    struct Self { let state: const *__State; }

    func makeSelf() -> Self { return Self(new __State(1, 0, new __Slot[4])); }

    lifecycle @__retain = onBindingCopied(exclusive, 0);
    lifecycle @__release = onScopeExit(exclusive, 0);

    @__retain func __share(v: Self) -> Void { v.state.refs += 1; }
    @__release func __drop(v: Self) -> Void {
        let p = v.state;
        p.refs -= 1;
        if (p.refs != 0) { return; }
        clear(v);
        let oldSlots = p.slots;
        delete[] oldSlots;
        delete p;
    }

    func size(v: Self) -> Int { return v.state.used; }
    func capacity(v: Self) -> Int { return len(v.state.slots); }

    func clear(v: Self) -> Void {
        let p = v.state;
        while (p.used > 0) {
            p.used -= 1;
            let oldBox = p.slots[p.used].box;
            delete oldBox;
        }
    }

    func reserve(v: Self, n: Int) -> Bool {
        if (n < 0) { return false; }
        if (n <= capacity(v)) { return true; }
        let p = v.state;
        let next = new __Slot[n];
        for (let i = 0; i < p.used; i++) { next[i] = p.slots[i]; }
        let oldSlots = p.slots;
        delete[] oldSlots;
        p.slots = next;
        return true;
    }

    func insert(v: Self, index: Int, value: T) -> Bool {
        let p = v.state;
        if (index < 0 || index > p.used) { return false; }
        if (p.used == capacity(v)) {
            if (p.used > 1073741823) { return false; }
            reserve(v, p.used * 2);
        }
        let i = p.used;
        while (i > index) {
            p.slots[i] = p.slots[i - 1];
            i--;
        }
        p.slots[index] = __Slot(new __Box(value));
        p.used += 1;
        return true;
    }

    func push(v: Self, value: T) -> Bool { return insert(v, size(v), value); }

    func getOr(v: Self, index: Int, fallback: T) -> T {
        if (index < 0 || index >= size(v)) { return fallback; }
        return v.state.slots[index].box.value;
    }
    func frontOr(v: Self, fallback: T) -> T { return getOr(v, 0, fallback); }
    func backOr(v: Self, fallback: T) -> T { return getOr(v, size(v) - 1, fallback); }

    func set(v: Self, index: Int, value: T) -> Bool {
        if (index < 0 || index >= size(v)) { return false; }
        let old = v.state.slots[index].box;
        v.state.slots[index] = __Slot(new __Box(value));
        delete old;
        return true;
    }

    func removeAt(v: Self, index: Int) -> Bool {
        let p = v.state;
        if (index < 0 || index >= p.used) { return false; }
        let old = p.slots[index].box;
        p.used -= 1;
        for (let i = index; i < p.used; i++) { p.slots[i] = p.slots[i + 1]; }
        delete old;
        return true;
    }

    func pop(v: Self) -> Bool { return removeAt(v, size(v) - 1); }

    func clone(v: Self) -> Self {
        let copy = makeSelf();
        reserve(copy, size(v));
        for (let i = 0; i < size(v); i++) { push(copy, v.state.slots[i].box.value); }
        return copy;
    }

    func cloneWith(v: Self, copyValue: Fn(T, T)) -> Self {
        let snapshot = clone(v);
        let copy = makeSelf();
        reserve(copy, size(snapshot));
        for (let i = 0; i < size(snapshot); i++) {
            push(copy, copyValue(snapshot.state.slots[i].box.value));
        }
        return copy;
    }

    // Algorithms operate on occupied slots. Predicates must not mutate the vector.
    @private func __swap(v: Self, i: Int, j: Int) -> Void {
        let p = v.state;
        let tmp = p.slots[i];
        p.slots[i] = p.slots[j];
        p.slots[j] = tmp;
    }

    func reverse(v: Self) -> Void {
        for (let i = 0; i < size(v) / 2; i++) { __swap(v, i, size(v) - 1 - i); }
    }

    func findIf(v: Self, predicate: Fn(T, Bool)) -> Int {
        for (let i = 0; i < size(v); i++) {
            if (predicate(v.state.slots[i].box.value)) { return i; }
        }
        return -1;
    }

    func countIf(v: Self, predicate: Fn(T, Bool)) -> Int {
        let n = 0;
        for (let i = 0; i < size(v); i++) {
            if (predicate(v.state.slots[i].box.value)) { n++; }
        }
        return n;
    }

    // Compact through a temporary so ownership stays consistent across branches.
    // The predicate must not mutate the vector.
    func any(v: Self, predicate: Fn(T, Bool)) -> Bool {
        return findIf(v, predicate) >= 0;
    }

    func all(v: Self, predicate: Fn(T, Bool)) -> Bool {
        for (let i = 0; i < size(v); i++) {
            if (!predicate(v.state.slots[i].box.value)) { return false; }
        }
        return true;
    }

    func filter(v: Self, predicate: Fn(T, Bool)) -> Self {
        let kept = makeSelf();
        reserve(kept, size(v));
        for (let i = 0; i < size(v); i++) {
            if (predicate(v.state.slots[i].box.value)) { push(kept, v.state.slots[i].box.value); }
        }
        return kept;
    }

    func eraseIf(v: Self, predicate: Fn(T, Bool)) -> Int {
        let kept = makeSelf();
        reserve(kept, size(v));
        let removed = 0;
        for (let i = 0; i < size(v); i++) {
            if (predicate(v.state.slots[i].box.value)) { removed++; }
            else { push(kept, v.state.slots[i].box.value); }
        }
        clear(v);
        for (let i = 0; i < size(kept); i++) { push(v, kept.state.slots[i].box.value); }
        return removed;
    }

    @private func __sift(v: Self, start: Int, n: Int, less: Fn(T, T, Bool)) -> Void {
        let p = v.state;
        let i = start;
        while (i < n / 2) {
            let child = i * 2 + 1;
            if (child + 1 < n && less(p.slots[child].box.value, p.slots[child + 1].box.value)) {
                child++;
            }
            if (!less(p.slots[i].box.value, p.slots[child].box.value)) { return; }
            __swap(v, i, child);
            i = child;
        }
    }

    func sortBy(v: Self, less: Fn(T, T, Bool)) -> Void {
        let n = size(v);
        let i = n / 2;
        while (i > 0) {
            i--;
            __sift(v, i, n, less);
        }
        while (n > 1) {
            n--;
            __swap(v, 0, n);
            __sift(v, 0, n, less);
        }
    }

    func lowerBound(v: Self, key: T, less: Fn(T, T, Bool)) -> Int {
        let low = 0;
        let high = size(v);
        while (low < high) {
            let mid = low + (high - low) / 2;
            if (less(v.state.slots[mid].box.value, key)) { low = mid + 1; }
            else { high = mid; }
        }
        return low;
    }

    func upperBound(v: Self, key: T, less: Fn(T, T, Bool)) -> Int {
        let low = 0;
        let high = size(v);
        while (low < high) {
            let mid = low + (high - low) / 2;
            if (less(key, v.state.slots[mid].box.value)) { high = mid; }
            else { low = mid + 1; }
        }
        return low;
    }
}
