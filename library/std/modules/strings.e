import std.records;

@native @private func elite_format_int(value: Int) -> String;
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
    return trim(view(s));
}

specialize ParsedInt = ValueResult(Int);

func parseInt(s: String) -> ParsedInt { return parseInt(view(s)); }

func parseInt(s: Slice(UInt8)) -> ParsedInt {
    let n = len(s);
    if (n == 0) { return ParsedInt(false, 0); }
    let negative = Int(s[0]) == 45;
    let i = 0;
    if (negative || Int(s[0]) == 43) { i++; }
    if (i == n) { return ParsedInt(false, 0); }
    let value = Int64(0);
    let limit = Int64(2147483647);
    if (negative) { limit += Int64(1); }
    while (i < n) {
        let digit = Int(s[i]) - 48;
        if (digit < 0 || digit > 9) { return ParsedInt(false, 0); }
        value = value * Int64(10) + Int64(digit);
        if (value > limit) { return ParsedInt(false, 0); }
        i++;
    }
    if (negative) { value = Int64(0) - value; }
    return ParsedInt(true, Int(value));
}

// String views borrow immutable bytes. Use v[start:end] for a subrange.
func size(v: Slice(UInt8)) -> Int { return len(v); }
func byteAt(v: Slice(UInt8), index: Int) -> Int {
    if (index < 0 || index >= len(v)) { return -1; }
    return Int(v[index]);
}
func toString(v: Slice(UInt8)) -> String { return stringFromBytes(v); }

@private func matches(v: Slice(UInt8), index: Int, needle: Slice(UInt8)) -> Bool {
    if (index < 0 || index > len(v) - len(needle)) { return false; }
    for (let i = 0; i < len(needle); i++) {
        if (v[index + i] != needle[i]) { return false; }
    }
    return true;
}

func startsWith(v: Slice(UInt8), prefix: String) -> Bool { return matches(v, 0, view(prefix)); }
func endsWith(v: Slice(UInt8), suffix: String) -> Bool {
    let needle = view(suffix);
    return matches(v, len(v) - len(needle), needle);
}

func find(v: Slice(UInt8), text: String, start: Int = 0) -> Int {
    let needle = view(text);
    if (start < 0 || start > len(v)) { return -1; }
    if (len(needle) == 0) { return start; }
    for (let i = start; i <= len(v) - len(needle); i++) {
        if (matches(v, i, needle)) { return i; }
    }
    return -1;
}

func trim(v: Slice(UInt8)) -> String {
    let i = 0;
    let j = len(v);
    while (i < j && space(Int(v[i]))) { i++; }
    while (j > i && space(Int(v[j - 1]))) { j--; }
    return toString(v[i:j]);
}

// Text operations on the standard contiguous byte vector. Only the final
// conversion takes a snapshot. Keep capacity growth geometric for small writes.
@native @private func elite_text_copy(data: *const UInt8, length: Int) -> String;

@private func room(b: std.Vector(UInt8), n: Int) -> Bool {
    if (n > 2147483647 - b.size()) { return false; }
    let needed = b.size() + n;
    let cap = b.capacity();
    if (needed <= cap) { return true; }
    if (cap <= 1073741823 && needed < cap * 2) { return b.reserve(cap * 2); }
    return b.reserve(needed);
}

func appendByte(b: std.Vector(UInt8), byte: Int) -> Bool {
    return byte > 0 && byte <= 255 && b.push(UInt8(byte));
}

func append(b: std.Vector(UInt8), v: Slice(UInt8)) -> Bool {
    if (!room(b, len(v))) { return false; }
    let p = b.state;
    for (let i = 0; i < len(v); i++) { p.slots[p.used + i] = v[i]; }
    p.used += len(v);
    return true;
}

func append(b: std.Vector(UInt8), text: String) -> Bool { return append(b, view(text)); }

func append(b: std.Vector(UInt8), other: std.Vector(UInt8)) -> Bool {
    let n = other.size();
    if (!room(b, n)) { return false; }
    let p = b.state;
    for (let i = 0; i < n; i++) { p.slots[p.used + i] = other.state.slots[i]; }
    p.used += n;
    return true;
}

func toString(b: std.Vector(UInt8)) -> String {
    return elite_text_copy(&b.state.slots[0], b.size());
}

// Format in reverse on the stack, then append in one pass without interning.
func appendInt(b: std.Vector(UInt8), value: Int) -> Bool {
    let digits: [UInt8; 11] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    let n = Int64(value);
    if (value < 0) { n = Int64(0) - n; }
    let count = 0;
    do {
        digits[count] = UInt8(n % Int64(10) + Int64(48));
        count++;
        n /= Int64(10);
    } while (n > Int64(0));
    if (value < 0) {
        digits[count] = UInt8(45);
        count++;
    }
    let p = b.state;
    if (!room(b, count)) { return false; }
    while (count > 0) {
        count--;
        p.slots[p.used] = digits[count];
        p.used += 1;
    }
    return true;
}
