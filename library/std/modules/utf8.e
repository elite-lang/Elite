import std.strings;

// Offsets stay in bytes. Invalid sequences report ok = false.
struct Utf8Decode { let ok: Bool; let value: Int; let next: Int; }

@private func continuation(c: Int) -> Bool { return c >= 128 && c <= 191; }

func decodeUtf8(text: StringView, offset: Int) -> Utf8Decode {
    let fail = Utf8Decode(false, 0, offset);
    if (!text.ok || offset < 0 || offset >= text.size()) { return fail; }
    let b0 = text.byteAt(offset);
    if (b0 < 128) { return Utf8Decode(true, b0, offset + 1); }
    if (b0 < 194) { return fail; }
    if (b0 < 224) {
        if (offset + 1 >= text.size()) { return fail; }
        let b1 = text.byteAt(offset + 1);
        if (!continuation(b1)) { return fail; }
        return Utf8Decode(true, (b0 - 192) * 64 + (b1 - 128), offset + 2);
    }
    if (b0 < 240) {
        if (offset + 2 >= text.size()) { return fail; }
        let b1 = text.byteAt(offset + 1);
        let b2 = text.byteAt(offset + 2);
        if (!continuation(b1) || !continuation(b2)) { return fail; }
        let value = (b0 - 224) * 4096 + (b1 - 128) * 64 + (b2 - 128);
        if (value < 2048) { return fail; }
        if (value >= 55296 && value <= 57343) { return fail; }
        return Utf8Decode(true, value, offset + 3);
    }
    if (b0 < 245) {
        if (offset + 3 >= text.size()) { return fail; }
        let b1 = text.byteAt(offset + 1);
        let b2 = text.byteAt(offset + 2);
        let b3 = text.byteAt(offset + 3);
        if (!continuation(b1) || !continuation(b2) || !continuation(b3)) { return fail; }
        let value = (b0 - 240) * 262144 + (b1 - 128) * 4096 + (b2 - 128) * 64 + (b3 - 128);
        if (value < 65536 || value > 1114111) { return fail; }
        return Utf8Decode(true, value, offset + 4);
    }
    return fail;
}

func decodeUtf8(text: String, offset: Int) -> Utf8Decode {
    return decodeUtf8(view(text), offset);
}

func validUtf8(text: StringView) -> Bool {
    if (!text.ok) { return false; }
    let i = 0;
    while (i < text.size()) {
        let decoded = decodeUtf8(text, i);
        if (!decoded.ok) { return false; }
        i = decoded.next;
    }
    return true;
}

func validUtf8(text: String) -> Bool { return validUtf8(view(text)); }

func utf8Count(text: StringView) -> Int {
    if (!text.ok) { return -1; }
    let i = 0;
    let n = 0;
    while (i < text.size()) {
        let decoded = decodeUtf8(text, i);
        if (!decoded.ok) { return -1; }
        i = decoded.next;
        n++;
    }
    return n;
}

func utf8Count(text: String) -> Int { return utf8Count(view(text)); }
