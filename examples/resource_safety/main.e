import safety;

// A deterministic short read. Failure leaves both buffers untouched.
func readSome(dst: [Int;], ok: Bool) -> Int {
    if (ok) { dst[0] = 42; return 1; }
    return -1;
}
func relay(spare: [Int;], dst: [Int;], ok: Bool) -> Int {
    return readSome(dst, ok);
}
func readFirst(a: [Int;], b: [Int;], ok: Bool) -> Int {
    return relay(b, a, ok);
}
func consume(ok: Bool) -> Int {
    let a = new Int[4];
    defer delete[] a;
    let b = new Int[4];
    defer delete[] b;
    let count = readFirst(a, b, ok);
    if (count <= 0) { return 0; }
    return a[0];
}
let cleanup = safety.checkOwnership(consume);
let initialized = safety.checkReads(consume);

func main() -> Int { return consume(false) + consume(true); }
