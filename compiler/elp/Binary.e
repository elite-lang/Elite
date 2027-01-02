import std.io;
import std.strings;

// The cursor borrows the archive buffer. Keep u32 values wide until a
// length has been checked against the remaining bytes.
struct ElpCursor { let data: [UInt8;]; let pos: Int; }

func readWord(c: *ElpCursor) -> Int64 {
    if (len(c.data) - c.pos < 4) { return Int64(-1); }
    let n = Int64(0);
    for (let i = 3; i >= 0; i--) {
        n = n * Int64(256) + Int64(c.data[c.pos + i]);
    }
    c.pos += 4;
    return n;
}

func readKey(c: *ElpCursor) -> String {
    let n = readWord(c);
    if (n < Int64(1) || n > Int64(1024) || n > Int64(len(c.data) - c.pos)) { return ""; }
    let key = std.Vector(UInt8)();
    for (let i = 0; i < Int(n); i++) {
        if (!key.appendByte(Int(c.data[c.pos + i]))) { return ""; }
    }
    c.pos += Int(n);
    return key.toString();
}

func writeWord(out: File, value: Int64) -> Bool {
    let n = value;
    for (let i = 0; i < 4; i++) {
        if (!out.writeByte(Int(n % Int64(256)))) { return false; }
        n = n / Int64(256);
    }
    return n == Int64(0);
}

func wordText(n: Int64) -> String {
    if (n < Int64(10)) { return toString(Int(n)); }
    return wordText(n / Int64(10)) + toString(Int(n % Int64(10)));
}

func keyBefore(a: String, b: String) -> Bool {
    let left = view(a);
    let right = view(b);
    for (let i = 0; i < left.size() && i < right.size(); i++) {
        if (left.byteAt(i) != right.byteAt(i)) { return left.byteAt(i) < right.byteAt(i); }
    }
    return left.size() < right.size();
}

// Payloads may contain NUL. Keep them in shared byte storage, never in String.
struct ElpStorage { let refs: Int; let data: [UInt8;]; }
struct ElpBytes { let state: const *ElpStorage; }

func elpBytes(size: Int) -> ElpBytes {
    return ElpBytes(new ElpStorage(1, new UInt8[size]));
}

lifecycle @shareBytes = onBindingCopied(exclusive, 0);
lifecycle @dropBytes = onScopeExit(exclusive, 0);
@shareBytes func retainBytes(b: ElpBytes) -> Void { b.state.refs += 1; }
@dropBytes func releaseBytes(b: ElpBytes) -> Void {
    let p = b.state;
    p.refs -= 1;
    if (p.refs == 0) { delete[] p.data; delete p; }
}
