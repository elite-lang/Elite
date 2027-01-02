import std.bytes;
import std.errors;
import std.fs;
import std.io;

func main() -> Int {
    let buffer = bytes();
    if (!buffer.append(0) || !buffer.append(255) || buffer.size() != 2) { return 1; }
    if (buffer.get(0) != 0 || buffer.get(1) != 255 || buffer.get(2) != -1) { return 2; }
    if (!buffer.set(1, 255) || buffer.set(0, 256) || buffer.set(-1, 1) || buffer.append(-1)) { return 3; }
    let alias = buffer;
    let cloned = buffer.clone();
    if (!alias.append(1) || cloned.size() != 2 || buffer.size() != 3) { return 4; }
    let copied = buffer.copy(0, 2);
    if (copied.size() != 2 || copied.get(0) != 0 || copied.get(1) != 255) { return 5; }
    let sliced = buffer.slice(1, 3);
    if (sliced.size() != 2 || sliced.get(0) != 255 || sliced.get(1) != 1) { return 6; }
    let invalid = buffer.copy(2, 1);
    if (invalid.size() != 0 || !buffer.reserve(8) || buffer.capacity() < 8) { return 7; }

    let stored = writeFileBytes("raw", buffer);
    if (!stored.ok || stored.code != 0) { return 8; }
    let loaded = readFileBytes("raw");
    let payload = loaded.bytes;
    if (!loaded.ok || payload.size() != 3) { return 9; }
    if (payload.get(0) != 0 || payload.get(1) != 255 || payload.get(2) != 1) { return 10; }
    let asText = readFile("raw");
    if (asText.ok || asText.code == 0) { return 11; }

    let missing = readFileBytes("missing/file");
    if (missing.ok || missing.code == 0) { return 12; }
    let opened = openRead("missing/file");
    if (opened.isOpen() || opened.code() == 0) { return 13; }
    let err = opened.error();
    let wrapped = err.withContext("loading");
    if (err.code == 0 || wrapped.code != err.code) { return 14; }
    let textMissing = readFile("missing/file");
    if (textMissing.ok || textMissing.code == 0) { return 15; }
    let denied = writeFileStatus("missing/file", "x");
    if (denied.ok || denied.code == 0) { return 16; }

    let input = openRead("raw");
    if (!input.isOpen() || input.tell() != Int64(0) || input.readByte() != 0) { return 17; }
    if (input.tell() != Int64(1) || !input.seek(Int64(0), 2) || input.tell() != Int64(3)) { return 18; }
    if (!input.seek(Int64(1)) || input.readByte() != 255) { return 19; }
    let rest = input.readBytes(8);
    let restBytes = rest.bytes;
    if (!rest.ok || restBytes.size() != 1 || restBytes.get(0) != 1) { return 20; }
    let end = input.readBytes(1);
    if (!end.eof || !input.close()) { return 21; }

    removePath("empty-bytes");
    let empty = readFileBytes("empty-bytes");
    if (empty.ok) { return 22; }
    let vacantWrite = bytes();
    let wroteEmpty = writeFileBytes("empty-bytes", vacantWrite);
    if (!wroteEmpty.ok) { return 23; }
    let vacant = readFileBytes("empty-bytes");
    let vacantBytes = vacant.bytes;
    if (!vacant.ok || vacantBytes.size() != 0) { return 24; }

    let text = fromString("A");
    if (text.size() != 1 || text.get(0) != 65) { return 25; }
    let decoded = toString(text);
    if (!decoded.ok || decoded.text != "A") { return 26; }
    let withNul = bytes();
    if (!withNul.append(65) || !withNul.append(0) || toString(withNul).ok) { return 27; }
    if (toHex(text) != "41" || toHex(bytes()) != "") { return 28; }
    let parsed = parseHexBytes("00ff");
    let parsedBytes = parsed.value;
    if (!parsed.ok || parsedBytes.size() != 2 || parsedBytes.get(0) != 0 || parsedBytes.get(1) != 255) { return 29; }
    let odd = parseHexBytes("abc");
    if (odd.ok || odd.error != 2) { return 30; }
    let bad = parseHexBytes("zz");
    if (bad.ok || bad.error != 2 || bad.position != 0) { return 31; }
    return 42;
}
