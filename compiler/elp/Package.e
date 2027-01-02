import compiler.elp.Binary;
import std.io;
import std.fs;
import std.strings;

struct ElpRecord {
    let key: String;
    let version: Int64;
    let required: Bool;
    let offset: Int;
    let length: Int;
}
specialize ElpRecords = std.SharedVector(ElpRecord);
struct ElpPackage { let version: Int; let records: ElpRecords; let bytes: ElpBytes; let error: String; }

@private func beforeRecord(a: ElpRecord, b: ElpRecord) -> Bool { return keyBefore(a.key, b.key); }
func emptyRecord() -> ElpRecord { return ElpRecord("", Int64(0), false, 0, 0); }

@private func decode(data: [UInt8;], records: ElpRecords) -> String {
    let c = ElpCursor(data, 4);
    if (len(data) < 4 || Int(data[0]) != 69 || Int(data[1]) != 76 ||
        Int(data[2]) != 80 || Int(data[3]) != 26) { return "invalid header"; }
    let version = readWord(&c);
    if (version != Int64(1) && version != Int64(2)) { return "unsupported format version"; }
    let count = readWord(&c);
    if (count < Int64(0) || count > Int64(65536)) { return "invalid record count"; }
    for (let i = 0; i < Int(count); i++) {
        let key = readKey(&c);
        if (key == "") { return "invalid record key"; }
        let v = readWord(&c);
        let flags = readWord(&c);
        let n = readWord(&c);
        if (v < Int64(0) || flags < Int64(0) || n < Int64(0)) { return "truncated integer"; }
        if (flags > Int64(1)) { return "unknown record flags"; }
        if (n > Int64(len(data) - c.pos)) { return "truncated string"; }
        if (!records.push(ElpRecord(key, v, flags == Int64(1), c.pos, Int(n)))) { return "too many records"; }
        c.pos += Int(n);
    }
    if (c.pos != len(data)) { return "unexpected trailing bytes"; }
    return canonicalize(records, len(data));
}

// Both imported and newly constructed directories must satisfy the wire limits.
@private func canonicalize(records: ElpRecords, available: Int) -> String {
    if (records.size() > 65536) { return "too many records"; }
    records.sortBy(beforeRecord);
    let total = 12;
    let previous = "";
    for (let i = 0; i < records.size(); i++) {
        let row = records.getOr(i, emptyRecord());
        if (len(row.key) == 0 || len(row.key) > 1024) { return "invalid record key"; }
        if (row.version < Int64(0) || row.version > Int64(4294967295)) { return "invalid record version"; }
        if (row.offset < 0 || row.length < 0 || row.length > available - row.offset) { return "invalid payload range"; }
        total += 16 + len(row.key);
        if (row.length > 134217728 - total) { return "size limit exceeded"; }
        total += row.length;
        if (previous == row.key) { return "invalid or duplicate record: " + row.key; }
        previous = row.key;
    }
    return "";
}

func inspectElp(pkg: ElpPackage) -> Bool {
    if (pkg.error != "") { return false; }
    let records = pkg.records;
    let version = pkg.version;
    if (!println("ELP v" + toString(version))) { return false; }
    for (let i = 0; i < records.size(); i++) {
        let row = records.getOr(i, emptyRecord());
        let flag = " optional ";
        if (row.required) { flag = " required "; }
        if (!println(row.key + " v" + wordText(row.version) + flag + toString(row.length) + " bytes")) {
            return false;
        }
    }
    return true;
}

// Reconstruct the directory in canonical order. Payloads are opaque bytes.
@private func encode(out: File, data: [UInt8;], records: ElpRecords) -> Bool {
    if (!out.write("ELP") || !out.writeByte(26) || !writeWord(out, Int64(2)) ||
        !writeWord(out, Int64(records.size()))) { return false; }
    for (let i = 0; i < records.size(); i++) {
        let row = records.getOr(i, emptyRecord());
        let flags = Int64(0);
        if (row.required) { flags = Int64(1); }
        if (!writeWord(out, Int64(len(row.key))) || !out.write(row.key) ||
            !writeWord(out, row.version) || !writeWord(out, flags) ||
            !writeWord(out, Int64(row.length))) { return false; }
        for (let j = 0; j < row.length; j++) {
            if (!out.writeByte(Int(data[row.offset + j]))) { return false; }
        }
    }
    return true;
}

func writeElp(path: String, data: [UInt8;], directory: ElpRecords) -> String {
    if (extension(path) != ".elp") { return "expected .elp output"; }
    let records = directory.clone();
    let error = canonicalize(records, len(data));
    if (error != "") { return error; }
    let temp = path + ".tmp";
    let out = openExclusive(temp);
    if (!out.isOpen()) { return "cannot stage package"; }
    let ok = encode(out, data, records);
    let closed = out.close();
    if (ok && closed && renamePath(temp, path).ok) { return ""; }
    removePath(temp);
    return "cannot save package";
}

@private func failedPackage(error: String) -> ElpPackage {
    return ElpPackage(0, makeElpRecords(), elpBytes(1), error);
}

func readElp(path: String) -> ElpPackage {
    let size = fileSize(path);
    if (!size.ok || !isFile(path)) { return failedPackage("cannot open package"); }
    if (size.bytes > Int64(134217728)) { return failedPackage("package too large"); }
    if (size.bytes < Int64(12)) { return failedPackage("invalid header"); }
    let input = openRead(path);
    if (!input.isOpen()) { return failedPackage("cannot open package"); }
    let bytes = elpBytes(Int(size.bytes));
    let data = bytes.state.data;
    for (let i = 0; i < len(data); i++) {
        let byte = input.readByte();
        if (byte < 0) { return failedPackage("truncated package"); }
        data[i] = UInt8(byte);
    }
    if (input.readByte() != -1) { return failedPackage("unexpected trailing bytes"); }
    let records = makeElpRecords();
    let error = decode(data, records);
    if (error != "") { return failedPackage(error); }
    return ElpPackage(Int(data[4]), records, bytes, "");
}
