// Copies share the backing store, including after growth.
struct VectorState {
    let refs: Int;
    let size: Int;
    let items: [Int;];
}

struct IntVector { let state: const *VectorState; }
struct VectorResult { let ok: Bool; let value: Int; }

func vector() -> IntVector {
    return IntVector(new VectorState(1, 0, new Int[4]));
}

lifecycle @share = onBindingCopied(exclusive, 0);
lifecycle @release = onScopeExit(exclusive, 0);

@share func retainVector(v: IntVector) -> Void {
    v.state.refs = v.state.refs + 1;
}

@release func releaseVector(v: IntVector) -> Void {
    let p = v.state;
    p.refs = p.refs - 1;
    if (p.refs == 0) {
        delete[] p.items;
        delete p;
    }
}

func size(v: IntVector) -> Int { return v.state.size; }
func capacity(v: IntVector) -> Int { return len(v.state.items); }

func reserve(v: IntVector, count: Int) -> Bool {
    if (count < 0) { return false; }
    if (count <= capacity(v)) { return true; }
    let p = v.state;
    let next = new Int[count];
    for (let i = 0; i < p.size; i++) { next[i] = p.items[i]; }
    delete[] p.items;
    p.items = next;
    return true;
}

func insert(v: IntVector, index: Int, value: Int) -> Bool {
    let p = v.state;
    if (index < 0 || index > p.size) { return false; }
    if (p.size == capacity(v)) {
        if (p.size > 1073741823) { return false; }
        reserve(v, p.size * 2);
    }
    let i = p.size;
    while (i > index) {
        p.items[i] = p.items[i - 1];
        i--;
    }
    p.items[index] = value;
    p.size = p.size + 1;
    return true;
}

func push(v: IntVector, value: Int) -> Bool { return insert(v, size(v), value); }

func at(v: IntVector, index: Int) -> VectorResult {
    if (index < 0 || index >= size(v)) { return VectorResult(false, 0); }
    return VectorResult(true, v.state.items[index]);
}

func set(v: IntVector, index: Int, value: Int) -> Bool {
    if (index < 0 || index >= size(v)) { return false; }
    v.state.items[index] = value;
    return true;
}

func removeAt(v: IntVector, index: Int) -> VectorResult {
    let result = at(v, index);
    if (!result.ok) { return result; }
    let p = v.state;
    p.size = p.size - 1;
    for (let i = index; i < p.size; i++) { p.items[i] = p.items[i + 1]; }
    return result;
}

func pop(v: IntVector) -> VectorResult { return removeAt(v, size(v) - 1); }
func clear(v: IntVector) -> Void { v.state.size = 0; }

func sort(v: IntVector) -> Void {
    let p = v.state;
    for (let i = 1; i < p.size; i++) {
        let item = p.items[i];
        let j = i;
        while (j > 0 && p.items[j - 1] > item) {
            p.items[j] = p.items[j - 1];
            j--;
        }
        p.items[j] = item;
    }
}

func clone(v: IntVector) -> IntVector {
    let copy = vector();
    reserve(copy, size(v));
    for (let i = 0; i < size(v); i++) { push(copy, v.state.items[i]); }
    return copy;
}
