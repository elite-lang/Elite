import std.records;

@private func elite_format_int(value: Int) -> String;
func toString(value: Int) -> String { return elite_format_int(value); }

func startsWith(s: String, prefix: String) -> Bool {
    return startsWith(view(s), prefix);
}

func endsWith(s: String, suffix: String) -> Bool {
    return endsWith(view(s), suffix);
}

func isDigit(c: Int) -> Bool { return c >= 48 && c <= 57; }

func isAlpha(c: Int) -> Bool {
    return (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
}

func isAlnum(c: Int) -> Bool { return isAlpha(c) || isDigit(c); }

func isSpace(c: Int) -> Bool {
    return c == 32 || (c >= 9 && c <= 13);
}

func hexDigit(c: Int) -> Int {
    if (c >= 48 && c <= 57) { return c - 48; }
    if (c >= 65 && c <= 70) { return c - 55; }
    if (c >= 97 && c <= 102) { return c - 87; }
    return -1;
}

func isHexDigit(c: Int) -> Bool { return hexDigit(c) >= 0; }

func isIdentStart(c: Int) -> Bool { return isAlpha(c) || c == 95; }

func isIdentContinue(c: Int) -> Bool { return isIdentStart(c) || isDigit(c); }

@private func space(c: Int) -> Bool { return isSpace(c); }

func trim(s: String) -> String {
    return toString(trim(view(s)));
}

specialize ParsedInt = ValueResult(Int);

func parseInt(s: String) -> ParsedInt { return parseInt(view(s)); }

func parseInt(s: StringView) -> ParsedInt {
    let parsed = parseIntDetail(s);
    return ParsedInt(parsed.ok, parsed.value);
}

// error: 0 ok, 1 empty, 2 invalid, 3 overflow. position is a byte offset.
struct ParsedIntDetail { let ok: Bool; let value: Int; let error: Int; let position: Int; }

func parseIntDetail(s: StringView) -> ParsedIntDetail {
    if (!s.ok) { return ParsedIntDetail(false, 0, 2, 0); }
    let n = s.length;
    if (n == 0) { return ParsedIntDetail(false, 0, 1, 0); }
    let negative = Int(s.data[0]) == 45;
    let i = 0;
    if (negative || Int(s.data[0]) == 43) { i++; }
    if (i == n) { return ParsedIntDetail(false, 0, 2, i); }
    let value = Int64(0);
    let limit = Int64(2147483647);
    if (negative) { limit += Int64(1); }
    while (i < n) {
        let digit = Int(s.data[i]) - 48;
        if (digit < 0 || digit > 9) { return ParsedIntDetail(false, 0, 2, i); }
        value = value * Int64(10) + Int64(digit);
        if (value > limit) { return ParsedIntDetail(false, 0, 3, i); }
        i++;
    }
    if (negative) { value = Int64(0) - value; }
    return ParsedIntDetail(true, Int(value), 0, n);
}

func parseIntDetail(s: String) -> ParsedIntDetail { return parseIntDetail(view(s)); }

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

func find(s: String, text: String, start: Int = 0) -> Int {
    return find(view(s), text, start);
}

func rfind(v: StringView, text: String, start: Int) -> Int {
    let needle = view(text);
    if (!v.ok || !needle.ok) { return -1; }
    let from = start;
    if (from < 0) { from = v.length; }
    if (from > v.length) { return -1; }
    if (needle.length == 0) { return from; }
    let last = from;
    if (last > v.length - needle.length) { last = v.length - needle.length; }
    let i = last;
    while (i >= 0) {
        if (matches(v, i, needle)) { return i; }
        i--;
    }
    return -1;
}

func rfind(v: StringView, text: String) -> Int { return rfind(v, text, v.size()); }

func rfind(s: String, text: String, start: Int) -> Int {
    return rfind(view(s), text, start);
}

func rfind(s: String, text: String) -> Int { return rfind(view(s), text); }

func contains(v: StringView, text: String) -> Bool { return find(v, text) >= 0; }
func contains(s: String, text: String) -> Bool { return find(view(s), text) >= 0; }

func compare(a: StringView, b: StringView) -> Int {
    if (!a.ok && !b.ok) { return 0; }
    if (!a.ok) { return -1; }
    if (!b.ok) { return 1; }
    let n = a.length;
    if (b.length < n) { n = b.length; }
    for (let i = 0; i < n; i++) {
        let x = Int(a.data[i]);
        let y = Int(b.data[i]);
        if (x < y) { return -1; }
        if (x > y) { return 1; }
    }
    if (a.length < b.length) { return -1; }
    if (a.length > b.length) { return 1; }
    return 0;
}

func compare(a: String, b: String) -> Int { return compare(view(a), view(b)); }
func compare(a: StringView, b: String) -> Int { return compare(a, view(b)); }
func compare(a: String, b: StringView) -> Int { return compare(view(a), b); }

// Copies share storage. Standard modules cannot instantiate std.Vector.
struct StringListState { let refs: Int; let used: Int; let items: [String;]; }
struct StringList { let state: const *StringListState; }

func stringList() -> StringList {
    return StringList(new StringListState(1, 0, new String[4]));
}

lifecycle @shareList = onBindingCopied(exclusive, 0);
lifecycle @dropList = onScopeExit(exclusive, 0);

@shareList func retainList(parts: StringList) -> Void { parts.state.refs += 1; }

@dropList func releaseList(parts: StringList) -> Void {
    let p = parts.state;
    p.refs -= 1;
    if (p.refs == 0) {
        delete[] p.items;
        delete p;
    }
}

func size(parts: StringList) -> Int { return parts.state.used; }

func getOr(parts: StringList, index: Int, fallback: String) -> String {
    if (index < 0 || index >= size(parts)) { return fallback; }
    return parts.state.items[index];
}

func push(parts: StringList, value: String) -> Bool {
    let p = parts.state;
    if (p.used == 2147483647) { return false; }
    let cap = len(p.items);
    if (p.used == cap) {
        let nextCap = cap * 2;
        if (cap > 1073741823) { nextCap = p.used + 1; }
        let next = new String[nextCap];
        for (let i = 0; i < p.used; i++) { next[i] = p.items[i]; }
        delete[] p.items;
        p.items = next;
    }
    p.items[p.used] = value;
    p.used += 1;
    return true;
}

func split(s: String, sep: String) -> StringList {
    let parts = stringList();
    if (len(sep) == 0) {
        parts.push(s);
        return parts;
    }
    let v = view(s);
    let start = 0;
    while (true) {
        let at = v.find(sep, start);
        if (at < 0) {
            parts.push(v.subview(start, v.size()).toString());
            break;
        }
        parts.push(v.subview(start, at).toString());
        start = at + len(sep);
    }
    return parts;
}

func join(parts: StringList, sep: String) -> String {
    let b = stringBuilder();
    for (let i = 0; i < parts.size(); i++) {
        if (i > 0 && !b.append(sep)) { return ""; }
        if (!b.append(parts.getOr(i, ""))) { return ""; }
    }
    return b.toString();
}

func replace(s: String, from: String, to: String) -> String {
    if (len(from) == 0) { return s; }
    let v = view(s);
    let b = stringBuilder();
    let start = 0;
    while (true) {
        let at = v.find(from, start);
        if (at < 0) {
            if (!b.append(v.subview(start, v.size()))) { return ""; }
            break;
        }
        if (!b.append(v.subview(start, at)) || !b.append(to)) { return ""; }
        start = at + len(from);
    }
    return b.toString();
}

@private func hexNibble(n: Int) -> Int {
    if (n < 10) { return 48 + n; }
    return 87 + n;
}

func escape(s: String) -> String {
    let b = stringBuilder();
    let v = view(s);
    for (let i = 0; i < v.size(); i++) {
        let c = v.byteAt(i);
        if (c == 92) {
            if (!b.append("\\\\")) { return ""; }
        } else if (c == 34) {
            if (!b.append("\\\"")) { return ""; }
        } else if (c == 10) {
            if (!b.append("\\n")) { return ""; }
        } else if (c == 13) {
            if (!b.append("\\r")) { return ""; }
        } else if (c == 9) {
            if (!b.append("\\t")) { return ""; }
        } else if (c < 32 || c == 127) {
            if (!b.append("\\x") || !b.appendByte(hexNibble(c / 16)) || !b.appendByte(hexNibble(c % 16))) {
                return "";
            }
        } else if (!b.appendByte(c)) { return ""; }
    }
    return b.toString();
}

struct UnescapeResult { let ok: Bool; let value: String; let position: Int; }

func unescape(s: String) -> UnescapeResult {
    let b = stringBuilder();
    let v = view(s);
    let i = 0;
    while (i < v.size()) {
        let c = v.byteAt(i);
        if (c != 92) {
            if (!b.appendByte(c)) { return UnescapeResult(false, "", i); }
            i++;
            continue;
        }
        if (i + 1 >= v.size()) { return UnescapeResult(false, "", i); }
        let e = v.byteAt(i + 1);
        if (e == 92 || e == 34 || e == 39) {
            if (!b.appendByte(e)) { return UnescapeResult(false, "", i); }
            i += 2;
        } else if (e == 110) {
            if (!b.appendByte(10)) { return UnescapeResult(false, "", i); }
            i += 2;
        } else if (e == 114) {
            if (!b.appendByte(13)) { return UnescapeResult(false, "", i); }
            i += 2;
        } else if (e == 116) {
            if (!b.appendByte(9)) { return UnescapeResult(false, "", i); }
            i += 2;
        } else if (e == 120) {
            if (i + 3 >= v.size()) { return UnescapeResult(false, "", i); }
            let hi = hexDigit(v.byteAt(i + 2));
            let lo = hexDigit(v.byteAt(i + 3));
            if (hi < 0 || lo < 0) { return UnescapeResult(false, "", i); }
            let decoded = hi * 16 + lo;
            if (decoded == 0 || !b.appendByte(decoded)) { return UnescapeResult(false, "", i); }
            i += 4;
        } else {
            return UnescapeResult(false, "", i);
        }
    }
    return UnescapeResult(true, b.toString(), v.size());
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
    b.state.refs += 1;
}

@dropBuilder func releaseBuilder(b: StringBuilder) -> Void {
    let p = b.state;
    p.refs -= 1;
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
        else { cap *= 2; }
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
    if (byte < 0 || byte > 255 || p.used == 2147483647) { return false; }
    reserve(b, p.used + 1);
    p.bytes[p.used] = UInt8(byte);
    p.used += 1;
    return true;
}

func append(b: StringBuilder, v: StringView) -> Bool {
    let p = b.state;
    if (!v.ok || v.length > 2147483647 - p.used) { return false; }
    reserve(b, p.used + v.length);
    for (let i = 0; i < v.length; i++) { p.bytes[p.used + i] = v.data[i]; }
    p.used += v.length;
    return true;
}

func append(b: StringBuilder, text: String) -> Bool { return append(b, view(text)); }
struct BuilderText { let ok: Bool; let text: String; }

func builderText(b: StringBuilder) -> BuilderText {
    for (let i = 0; i < size(b); i++) {
        if (Int(b.state.bytes[i]) == 0) { return BuilderText(false, ""); }
    }
    if (size(b) == 0) { return BuilderText(true, ""); }
    return BuilderText(true, elite_text_copy(&b.state.bytes[0], size(b)));
}

func toString(b: StringBuilder) -> String {
    let text = builderText(b);
    if (!text.ok) { return ""; }
    return text.text;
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
        n /= Int64(10);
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
        p.used += 1;
    }
    return true;
}

@private func appendUnsigned(b: StringBuilder, value: UInt64, negative: Bool) -> Bool {
    let digits: [UInt8; 21] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    let n = value;
    let count = 0;
    do {
        digits[count] = UInt8(n % UInt64(10) + UInt64(48));
        count++;
        n /= UInt64(10);
    } while (n > UInt64(0));
    if (negative) {
        digits[count] = UInt8(45);
        count++;
    }
    let p = b.state;
    if (count > 2147483647 - p.used) { return false; }
    reserve(b, p.used + count);
    while (count > 0) {
        count--;
        p.bytes[p.used] = digits[count];
        p.used += 1;
    }
    return true;
}

func appendInt64(b: StringBuilder, value: Int64) -> Bool {
    if (value >= Int64(0)) { return appendUnsigned(b, UInt64(value), false); }
    let magnitude = UInt64(0) - UInt64(value);
    return appendUnsigned(b, magnitude, true);
}

func toString(value: Int64) -> String {
    let b = stringBuilder();
    if (!b.appendInt64(value)) { return ""; }
    return b.toString();
}

func toString(value: UInt64) -> String {
    let b = stringBuilder();
    if (!appendUnsigned(b, value, false)) { return ""; }
    return b.toString();
}

func toString(value: Bool) -> String {
    if (value) { return "true"; }
    return "false";
}

// error: 0 ok, 1 empty, 2 invalid, 3 overflow. position is a byte offset.
struct ParsedInt64 { let ok: Bool; let value: Int64; let error: Int; let position: Int; }
struct ParsedUInt64 { let ok: Bool; let value: UInt64; let error: Int; let position: Int; }

@private func parsedInt64Fail(error: Int, position: Int) -> ParsedInt64 {
    return ParsedInt64(false, Int64(0), error, position);
}

@private func parsedUInt64Fail(error: Int, position: Int) -> ParsedUInt64 {
    return ParsedUInt64(false, UInt64(0), error, position);
}

func parseInt64(s: StringView) -> ParsedInt64 {
    if (!s.ok) { return parsedInt64Fail(2, 0); }
    let n = s.length;
    if (n == 0) { return parsedInt64Fail(1, 0); }
    let negative = Int(s.data[0]) == 45;
    let i = 0;
    if (negative || Int(s.data[0]) == 43) { i++; }
    if (i == n) { return parsedInt64Fail(2, i); }
    let value = UInt64(0);
    let limit = UInt64(9223372036854775807);
    let maxLimit = limit + UInt64(1);
    let cap = limit;
    if (negative) { cap = maxLimit; }
    while (i < n) {
        let digit = Int(s.data[i]) - 48;
        if (digit < 0 || digit > 9) { return parsedInt64Fail(2, i); }
        if (value > cap / UInt64(10) || (value == cap / UInt64(10) && UInt64(digit) > cap % UInt64(10))) {
            return parsedInt64Fail(3, i);
        }
        value = value * UInt64(10) + UInt64(digit);
        i++;
    }
    if (negative) {
        if (value == maxLimit) {
            return ParsedInt64(true, Int64(0) - Int64(9223372036854775807) - Int64(1), 0, n);
        }
        return ParsedInt64(true, Int64(0) - Int64(value), 0, n);
    }
    return ParsedInt64(true, Int64(value), 0, n);
}

func parseInt64(s: String) -> ParsedInt64 { return parseInt64(view(s)); }

func parseUInt64(s: StringView) -> ParsedUInt64 {
    if (!s.ok) { return parsedUInt64Fail(2, 0); }
    let n = s.length;
    if (n == 0) { return parsedUInt64Fail(1, 0); }
    let i = 0;
    if (Int(s.data[0]) == 43) { i++; }
    if (i == n) { return parsedUInt64Fail(2, i); }
    if (Int(s.data[0]) == 45) { return parsedUInt64Fail(2, 0); }
    let value = UInt64(0);
    let cap = UInt64(18446744073709551615);
    while (i < n) {
        let digit = Int(s.data[i]) - 48;
        if (digit < 0 || digit > 9) { return parsedUInt64Fail(2, i); }
        if (value > cap / UInt64(10) || (value == cap / UInt64(10) && UInt64(digit) > cap % UInt64(10))) {
            return parsedUInt64Fail(3, i);
        }
        value = value * UInt64(10) + UInt64(digit);
        i++;
    }
    return ParsedUInt64(true, value, 0, n);
}

func parseUInt64(s: String) -> ParsedUInt64 { return parseUInt64(view(s)); }

func parseHex(s: StringView) -> ParsedUInt64 {
    if (!s.ok) { return parsedUInt64Fail(2, 0); }
    let n = s.length;
    if (n == 0) { return parsedUInt64Fail(1, 0); }
    let i = 0;
    if (Int(s.data[0]) == 43) { i++; }
    if (i == n) { return parsedUInt64Fail(2, i); }
    if (i + 1 < n && Int(s.data[i]) == 48 && (Int(s.data[i + 1]) == 120 || Int(s.data[i + 1]) == 88)) {
        i += 2;
    }
    if (i == n) { return parsedUInt64Fail(2, i); }
    let value = UInt64(0);
    let cap = UInt64(18446744073709551615);
    while (i < n) {
        let digit = hexDigit(Int(s.data[i]));
        if (digit < 0) { return parsedUInt64Fail(2, i); }
        if (value > cap / UInt64(16) || (value == cap / UInt64(16) && UInt64(digit) > cap % UInt64(16))) {
            return parsedUInt64Fail(3, i);
        }
        value = value * UInt64(16) + UInt64(digit);
        i++;
    }
    return ParsedUInt64(true, value, 0, n);
}

func parseHex(s: String) -> ParsedUInt64 { return parseHex(view(s)); }

// Replace each "{}" with the next value. "{{" and "}}" emit a single brace.
// A mismatched placeholder count returns an empty string.
func format(pattern: String, values: StringList) -> String {
    let v = view(pattern);
    let b = stringBuilder();
    let used = 0;
    let i = 0;
    while (i < v.length) {
        let c = byteAt(v, i);
        if (c == 123 && i + 1 < v.length && byteAt(v, i + 1) == 123) {
            if (!b.appendByte(123)) { return ""; }
            i += 2;
        } else if (c == 125 && i + 1 < v.length && byteAt(v, i + 1) == 125) {
            if (!b.appendByte(125)) { return ""; }
            i += 2;
        } else if (c == 123 && i + 1 < v.length && byteAt(v, i + 1) == 125) {
            if (used >= values.size() || !b.append(values.getOr(used, ""))) { return ""; }
            used += 1;
            i += 2;
        } else if (c == 123 || c == 125) {
            return "";
        } else {
            if (!b.appendByte(c)) { return ""; }
            i++;
        }
    }
    if (used != values.size()) { return ""; }
    return b.toString();
}
