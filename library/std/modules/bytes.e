import std.strings;

// Shared growable storage for raw bytes, including NUL.
struct BytesState { let refs: Int; let used: Int; let data: [UInt8;]; }
struct Bytes { let state: const *BytesState; }
struct TextBytes { let ok: Bool; let text: String; }
struct HexBytes { let ok: Bool; let value: Bytes; let error: Int; let position: Int; }

func bytes() -> Bytes {
    return Bytes(new BytesState(1, 0, new UInt8[32]));
}

func bytes(size: Int) -> Bytes {
    if (size <= 0) { return bytes(); }
    let data = new UInt8[size];
    for (let i = 0; i < size; i++) { data[i] = UInt8(0); }
    return Bytes(new BytesState(1, size, data));
}

lifecycle @shareBytes = onBindingCopied(exclusive, 0);
lifecycle @dropBytes = onScopeExit(exclusive, 0);

@shareBytes func retainBytes(b: Bytes) -> Void { b.state.refs += 1; }
@dropBytes func releaseBytes(b: Bytes) -> Void {
    let p = b.state;
    p.refs -= 1;
    if (p.refs == 0) {
        delete[] p.data;
        delete p;
    }
}

func size(b: Bytes) -> Int { return b.state.used; }
func capacity(b: Bytes) -> Int { return len(b.state.data); }
func clear(b: Bytes) -> Void { b.state.used = 0; }

func reserve(b: Bytes, n: Int) -> Bool {
    if (n < 0) { return false; }
    let cap = capacity(b);
    if (n <= cap) { return true; }
    while (cap < n) {
        if (cap > 1073741823) { cap = n; }
        else { cap *= 2; }
    }
    let p = b.state;
    let next = new UInt8[cap];
    for (let i = 0; i < p.used; i++) { next[i] = p.data[i]; }
    delete[] p.data;
    p.data = next;
    return true;
}

func get(b: Bytes, index: Int) -> Int {
    if (index < 0 || index >= size(b)) { return -1; }
    return Int(b.state.data[index]);
}

func set(b: Bytes, index: Int, byte: Int) -> Bool {
    if (index < 0 || index >= size(b) || byte < 0 || byte > 255) { return false; }
    b.state.data[index] = UInt8(byte);
    return true;
}

func append(b: Bytes, byte: Int) -> Bool {
    let p = b.state;
    if (byte < 0 || byte > 255 || p.used == 2147483647) { return false; }
    if (!reserve(b, p.used + 1)) { return false; }
    p.data[p.used] = UInt8(byte);
    p.used += 1;
    return true;
}

func append(b: Bytes, other: Bytes) -> Bool {
    let p = b.state;
    let n = size(other);
    if (n > 2147483647 - p.used) { return false; }
    if (!reserve(b, p.used + n)) { return false; }
    for (let i = 0; i < n; i++) { p.data[p.used + i] = other.state.data[i]; }
    p.used += n;
    return true;
}

func copy(b: Bytes) -> Bytes {
    let out = bytes();
    if (!out.append(b)) { return bytes(); }
    return out;
}

func copy(b: Bytes, start: Int, end: Int) -> Bytes {
    if (start < 0 || end < start || end > size(b)) { return bytes(); }
    let out = bytes();
    if (!reserve(out, end - start)) { return bytes(); }
    let p = out.state;
    for (let i = start; i < end; i++) {
        p.data[p.used] = b.state.data[i];
        p.used += 1;
    }
    return out;
}

func slice(b: Bytes, start: Int, end: Int) -> Bytes { return copy(b, start, end); }

func clone(b: Bytes) -> Bytes { return copy(b); }

func fromString(text: String) -> Bytes {
    let v = view(text);
    let out = bytes();
    if (!out.reserve(v.length)) { return out; }
    for (let i = 0; i < v.length; i++) {
        if (!out.append(byteAt(v, i))) { return bytes(); }
    }
    return out;
}

// Succeeds only when the buffer contains no NUL.
func toString(b: Bytes) -> TextBytes {
    let builder = stringBuilder();
    for (let i = 0; i < size(b); i++) {
        let byte = get(b, i);
        if (byte == 0 || !builder.appendByte(byte)) { return TextBytes(false, ""); }
    }
    return TextBytes(true, builder.toString());
}

@private func hexChar(n: Int) -> Int {
    if (n < 10) { return 48 + n; }
    return 87 + n;
}

func toHex(b: Bytes) -> String {
    let builder = stringBuilder();
    for (let i = 0; i < size(b); i++) {
        let byte = get(b, i);
        if (!builder.appendByte(hexChar(byte / 16)) || !builder.appendByte(hexChar(byte % 16))) { return ""; }
    }
    return builder.toString();
}

// Decode an even-length hex string. error 2 is invalid input, 3 is overflow.
func parseHexBytes(text: String) -> HexBytes {
    let v = view(text);
    if (v.length % 2 != 0) { return HexBytes(false, bytes(), 2, v.length); }
    let out = bytes();
    let i = 0;
    while (i < v.length) {
        let hi = hexDigit(byteAt(v, i));
        if (hi < 0) { return HexBytes(false, bytes(), 2, i); }
        let lo = hexDigit(byteAt(v, i + 1));
        if (lo < 0) { return HexBytes(false, bytes(), 2, i + 1); }
        if (!out.append(hi * 16 + lo)) { return HexBytes(false, bytes(), 3, i); }
        i += 2;
    }
    return HexBytes(true, out, 0, v.length);
}
