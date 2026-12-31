// An occupied slot owns one box. Shifting or growing moves only its pointer.
// Deleting the box runs the element's normal Elite lifecycle hooks.
struct __Box { let value: T; }
struct __Slot { let box: *__Box; }
struct __State { let refs: Int; let used: Int; let slots: [__Slot;]; }
struct Self { let state: const *__State; }

func makeSelf() -> Self { return Self(new __State(1, 0, new __Slot[4])); }

lifecycle @__retain = onBindingCopied(exclusive, 0);
lifecycle @__release = onScopeExit(exclusive, 0);

@__retain func __share(v: Self) -> Void { v.state.refs = v.state.refs + 1; }
@__release func __drop(v: Self) -> Void {
    let p = v.state;
    p.refs = p.refs - 1;
    if (p.refs == 0) {
        clear(v);
        delete[] p.slots;
        delete p;
    }
}

func size(v: Self) -> Int { return v.state.used; }
func capacity(v: Self) -> Int { return len(v.state.slots); }

func clear(v: Self) -> Void {
    let p = v.state;
    while (p.used > 0) {
        p.used = p.used - 1;
        delete p.slots[p.used].box;
    }
}

func reserve(v: Self, n: Int) -> Bool {
    if (n < 0) { return false; }
    if (n <= capacity(v)) { return true; }
    let p = v.state;
    let next = new __Slot[n];
    for (let i = 0; i < p.used; i++) { next[i] = p.slots[i]; }
    delete[] p.slots;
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
    p.used = p.used + 1;
    return true;
}

func push(v: Self, value: T) -> Bool { return insert(v, size(v), value); }

func getOr(v: Self, index: Int, fallback: T) -> T {
    if (index < 0 || index >= size(v)) { return fallback; }
    return v.state.slots[index].box.value;
}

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
    p.used = p.used - 1;
    for (let i = index; i < p.used; i++) { p.slots[i] = p.slots[i + 1]; }
    delete old;
    return true;
}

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
