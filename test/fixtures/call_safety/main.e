func reset(p: *Int) -> Int { *p = 0; return 0; }
func inspect(p: *Int) -> Int { return *p; }
func forward(a: *Int, b: *Int) -> Int { return reset(b); }
func bad(a: *Int, b: *Int) -> Int { return forward(b, a); }
func maybe(a: *Int, b: *Int) -> Int { return forward(a, b); }
func safe(a: *Int) -> Int { return inspect(a); }
func apply(p: *Int, f: Fn(*Int, Int)) -> Int { return f(p); }
func relay(p: *Int, f: Fn(*Int, Int)) -> Int { return apply(p, f); }
func viaCallback(p: *Int) -> Int { return relay(p, reset); }
func viaRead(p: *Int) -> Int { return relay(p, inspect); }
func recursive(p: *Int, n: Int) -> Int {
    if (n == 0) { return reset(p); }
    return recursive(p, n - 1);
}
func foreign(p: *Int) -> Int;
func opaque(p: *Int) -> Int { return foreign(p); }
func copy(dst: Slice(Int), src: Slice(Int)) -> Int { return dst[0] + src[0]; }
func adjacent(v: Slice(Int), n: Int) -> Int { return copy(v[0:n], v[n:8]); }
func overlap(v: Slice(Int)) -> Int { return copy(v[0:4], v[2:6]); }
func sameBase(v: Slice(Int)) -> Int { return copy(v[0:4], v[4:8]); }
func twoBases(v: Slice(Int), w: Slice(Int)) -> Int { return copy(v[0:4], w[4:8]); }
func shifted(v: Slice(Int)) -> Int { return copy(v[0:8][0:4], v[2:10][4:8]); }
func identity(p: *Int) -> *Int { return p; }
func returnSecond(a: *Int, b: *Int) -> *Int { identity(a); return identity(b); }
func shiftedOverlap(v: Slice(Int)) -> Int { return copy(v[0:8][3:6], v[2:10][0:3]); }
struct Pair { let left: Int; let right: Int; }
func fields(p: Pair) -> Int { return p.left + p.right; }
func arrays() -> Int {
    let a = [1,2,3,4];
    let b = [1,2,3,4];
    let s = a[0:2];
    let t = b[0:2];
    return s[0] + t[0];
}
func known() -> Int { let k = 42; return k; }

func save(dst: **Int, p: *Int) -> Int { *dst = p; return 0; }
func saveVia(p: *Int, slot: **Int) -> Int { return save(slot, p); }
func exported(slot: **Int, a: *Int, b: *Int) -> Int { return saveVia(b, slot); }
func dispose(p: *Int) -> Int { delete p; return 0; }
func disposeVia(a: *Int, b: *Int) -> Int { return dispose(b); }
func disposeFirst(a: *Int, b: *Int) -> Int { return disposeVia(b, a); }
func evenStep(p: *Int, n: Int) -> Int {
    if (n == 0) { return reset(p); }
    return oddStep(p, n - 1);
}
func oddStep(p: *Int, n: Int) -> Int { return evenStep(p, n - 1); }
func chooseAction(p: *Int, flag: Bool) -> Int {
    let f = if (flag) { reset } else { dispose };
    return f(p);
}
func chooseVia(p: *Int, flag: Bool) -> Int {
    let f = if (flag) { inspect } else { reset };
    return relay(p, f);
}
func applyPointer(f: Fn(*Int, *Int), p: *Int) -> *Int { return f(p); }
func returnPointer(a: *Int, b: *Int) -> *Int { return applyPointer(identity, b); }
func fill(buf: [Int;], ok: Bool) -> Int {
    if (ok) { buf[0] = 7; buf[1] = 8; return 2; }
    return -1;
}
func shortRead(unused: [Int;], dst: [Int;], ok: Bool) -> Int { return fill(dst, ok); }
func readFirst(a: [Int;], b: [Int;], ok: Bool) -> Int { return shortRead(b, a, ok); }
func partial(buf: [Int;], ok: Bool) -> Int {
    buf[0] = 1;
    if (ok) { buf[1] = 2; return 2; }
    return 2;
}
func missingFirst(buf: [Int;]) -> Int { buf[1] = 3; return 2; }
func throughLocal(buf: [Int;], ok: Bool) -> Int { let count = fill(buf, ok); return count; }
func changedLocal(buf: [Int;], ok: Bool) -> Int { let count = fill(buf, ok); count = 2; return count; }
func escapeCopy(p: *Int, slot: **Int) -> Int { let q = p; return save(slot, q); }
func disposeCopy(p: *Int) -> Int { let q = p; delete q; return 0; }
func aliasCopy(p: *Int) -> *Int { let q = identity(p); return q; }
