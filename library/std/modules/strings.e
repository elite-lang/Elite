@private func elite_format_int(value: Int) -> String;
func toString(value: Int) -> String { return elite_format_int(value); }

func startsWith(s: String, prefix: String) -> Bool {
    return startsWith(view(s), prefix);
}

func endsWith(s: String, suffix: String) -> Bool {
    return endsWith(view(s), suffix);
}

@private func space(c: Int) -> Bool {
    return c == 32 || (c >= 9 && c <= 13);
}

func trim(s: String) -> String {
    return toString(trim(view(s)));
}

struct ParsedInt { let ok: Bool; let value: Int; }

func parseInt(s: String) -> ParsedInt { return parseInt(view(s)); }

func parseInt(s: StringView) -> ParsedInt {
    let n = s.length;
    if (!s.ok || n == 0) { return ParsedInt(false, 0); }
    let negative = Int(s.data[0]) == 45;
    let i = 0;
    if (negative || Int(s.data[0]) == 43) { i++; }
    if (i == n) { return ParsedInt(false, 0); }
    let value = Int64(0);
    let limit = Int64(2147483647);
    if (negative) { limit = limit + Int64(1); }
    while (i < n) {
        let digit = Int(s.data[i]) - 48;
        if (digit < 0 || digit > 9) { return ParsedInt(false, 0); }
        value = value * Int64(10) + Int64(digit);
        if (value > limit) { return ParsedInt(false, 0); }
        i++;
    }
    if (negative) { value = Int64(0) - value; }
    return ParsedInt(true, Int(value));
}

// A view borrows immutable bytes. A subview never enters the string pool.
@private func elite_text_data(text: String) -> *const UInt8;
@private func elite_text_copy(data: *const UInt8, length: Int) -> String;
struct StringView {
    let data: const *const UInt8;
    let length: const Int;
    let ok: const Bool;
}

func view(text: String) -> StringView {
    return StringView(elite_text_data(text), len(text), true);
}

func size(v: StringView) -> Int { return v.length; }

func subview(v: StringView, start: Int, end: Int) -> StringView {
    if (!v.ok || start < 0 || end < start || end > v.length) {
        return StringView(null, 0, false);
    }
    return StringView(v.data + start, end - start, true);
}

func byteAt(v: StringView, index: Int) -> Int {
    if (!v.ok || index < 0 || index >= v.length) { return -1; }
    return Int(v.data[index]);
}

func toString(v: StringView) -> String {
    if (!v.ok || v.length == 0) { return ""; }
    return elite_text_copy(v.data, v.length);
}

@private func matches(v: StringView, index: Int, needle: StringView) -> Bool {
    if (!v.ok || !needle.ok || index < 0 || index > v.length - needle.length) { return false; }
    for (let i = 0; i < needle.length; i++) {
        if (v.data[index + i] != needle.data[i]) { return false; }
    }
    return true;
}

func startsWith(v: StringView, prefix: String) -> Bool { return matches(v, 0, view(prefix)); }
func endsWith(v: StringView, suffix: String) -> Bool {
    let needle = view(suffix);
    return matches(v, v.length - needle.length, needle);
}

func find(v: StringView, text: String, start: Int = 0) -> Int {
    let needle = view(text);
    if (!v.ok || start < 0 || start > v.length) { return -1; }
    if (needle.length == 0) { return start; }
    for (let i = start; i <= v.length - needle.length; i++) {
        if (matches(v, i, needle)) { return i; }
    }
    return -1;
}

func trim(v: StringView) -> StringView {
    let i = 0;
    let j = v.length;
    while (i < j && space(Int(v.data[i]))) { i++; }
    while (j > i && space(Int(v.data[j - 1]))) { j--; }
    return subview(v, i, j);
}

// No borrowed access to mutable storage. toString takes an immutable snapshot.
struct BuilderState { let refs: Int; let used: Int; let bytes: [UInt8;]; }
struct StringBuilder { let state: const *BuilderState; }

func stringBuilder() -> StringBuilder {
    return StringBuilder(new BuilderState(1, 0, new UInt8[32]));
}

lifecycle @shareBuilder = onBindingCopied(exclusive, 0);
lifecycle @dropBuilder = onScopeExit(exclusive, 0);

@shareBuilder func retainBuilder(b: StringBuilder) -> Void {
    b.state.refs = b.state.refs + 1;
}

@dropBuilder func releaseBuilder(b: StringBuilder) -> Void {
    let p = b.state;
    p.refs = p.refs - 1;
    if (p.refs == 0) {
        delete[] p.bytes;
        delete p;
    }
}

func size(b: StringBuilder) -> Int { return b.state.used; }
func capacity(b: StringBuilder) -> Int { return len(b.state.bytes); }
func clear(b: StringBuilder) -> Void { b.state.used = 0; }

func reserve(b: StringBuilder, n: Int) -> Bool {
    if (n < 0) { return false; }
    let cap = capacity(b);
    if (n <= cap) { return true; }
    while (cap < n) {
        if (cap > 1073741823) { cap = n; }
        else { cap = cap * 2; }
    }
    let p = b.state;
    let next = new UInt8[cap];
    for (let i = 0; i < p.used; i++) { next[i] = p.bytes[i]; }
    delete[] p.bytes;
    p.bytes = next;
    return true;
}

func appendByte(b: StringBuilder, byte: Int) -> Bool {
    let p = b.state;
    if (byte <= 0 || byte > 255 || p.used == 2147483647) { return false; }
    reserve(b, p.used + 1);
    p.bytes[p.used] = UInt8(byte);
    p.used = p.used + 1;
    return true;
}

func append(b: StringBuilder, v: StringView) -> Bool {
    let p = b.state;
    if (!v.ok || v.length > 2147483647 - p.used) { return false; }
    reserve(b, p.used + v.length);
    for (let i = 0; i < v.length; i++) { p.bytes[p.used + i] = v.data[i]; }
    p.used = p.used + v.length;
    return true;
}

func append(b: StringBuilder, text: String) -> Bool { return append(b, view(text)); }
func toString(b: StringBuilder) -> String {
    return elite_text_copy(&b.state.bytes[0], size(b));
}

func clone(b: StringBuilder) -> StringBuilder {
    let copy = stringBuilder();
    reserve(copy, size(b));
    let p = copy.state;
    for (let i = 0; i < size(b); i++) { p.bytes[i] = b.state.bytes[i]; }
    p.used = size(b);
    return copy;
}

// Format in reverse on the stack, then append in one pass without interning.
func appendInt(b: StringBuilder, value: Int) -> Bool {
    let digits: [UInt8; 11] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    let n = Int64(value);
    if (value < 0) { n = Int64(0) - n; }
    let count = 0;
    do {
        digits[count] = UInt8(n % Int64(10) + Int64(48));
        count++;
        n = n / Int64(10);
    } while (n > Int64(0));
    if (value < 0) {
        digits[count] = UInt8(45);
        count++;
    }
    let p = b.state;
    if (count > 2147483647 - p.used) { return false; }
    reserve(b, p.used + count);
    while (count > 0) {
        count--;
        p.bytes[p.used] = digits[count];
        p.used = p.used + 1;
    }
    return true;
}
