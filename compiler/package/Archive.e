import compiler.package.Sources;
import std.fs;
import std.io;
import std.strings;

// Only the dependency index is retained. No IR or syntax is executed.
struct ArchiveUnit { let name: String; let imports: SourceNames; }
specialize ArchiveUnits = std.Vector(ArchiveUnit);
specialize RecordKeys = std.Set(String);

struct Cursor { let pos: Int; let end: Int; let remaining: Int; }

@private func byte(file: File, c: *Cursor) -> Int {
    if (c.pos >= c.end) { return -1; }
    let n = file.readByte();
    if (n < 0) { return -1; }
    c.pos++;
    return n;
}

@private func number(file: File, c: *Cursor) -> Int {
    let result = 0;
    for (let i = 0; i < 4; i++) {
        let b = byte(file, c);
        if (b < 0) { return -1; }
        result = result | (b << (8 * i));
    }
    return result;
}

@private func skip(file: File, c: *Cursor, count: Int) -> Bool {
    if (count < 0 || count > c.end - c.pos) { return false; }
    for (let i = 0; i < count; i++) {
        if (file.readByte() < 0) { return false; }
    }
    c.pos += count;
    return true;
}

@private func text(file: File, c: *Cursor, limit: Int) -> String {
    let n = number(file, c);
    if (n <= 0 || n > limit || n > c.end - c.pos) { return ""; }
    let out = stringBuilder();
    for (let i = 0; i < n; i++) {
        if (!out.appendByte(byte(file, c))) { return ""; }
    }
    return out.toString();
}

@private func addImport(names: SourceNames, name: String) -> Bool {
    if (name == "") { return false; }
    for (let i = 0; i < names.size(); i++) {
        if (names.getOr(i, "") == name) { return true; }
    }
    return names.push(name);
}

@private func image(file: File, c: *Cursor, names: SourceNames) -> Bool {
    if (number(file, c) != 827476293) { return false; } // EIR1
    let count = number(file, c);
    if (count < 0 || count > 1000000 || count > (c.end - c.pos) / 4) { return false; }
    for (let i = 0; i < count; i++) {
        if (!addImport(names, text(file, c, c.end))) { return false; }
    }
    return skip(file, c, c.end - c.pos);
}

// Residual syntax can contribute imports even when a unit has no IR.
@private func syntaxNode(file: File, c: *Cursor, names: SourceNames, depth: Int) -> Bool {
    if (depth > 256) { return false; }
    let kind = text(file, c, c.end);
    if (kind == "" || !skip(file, c, 24)) { return false; }
    let fields = number(file, c);
    if (fields < 0 || fields > (c.end - c.pos) / 12) { return false; }
    for (let i = 0; i < fields; i++) {
        let field = text(file, c, c.end);
        let tag = number(file, c);
        let n = number(file, c);
        if (field == "" || tag < 0 || tag > 3 || n < 0 || n > c.remaining) { return false; }
        c.remaining -= n;
        for (let j = 0; j < n; j++) {
            if (tag == 2) {
                if (!syntaxNode(file, c, names, depth + 1)) { return false; }
            } else if (tag == 0 && depth == 1 && kind == "Elite.ImportDecl" && field == "path") {
                if (!addImport(names, text(file, c, c.end))) { return false; }
            } else {
                if ((tag == 0 || tag == 3) && !skip(file, c, number(file, c))) { return false; }
                if (tag != 0 && !skip(file, c, 8)) { return false; }
            }
        }
    }
    return true;
}

func archiveIndex(units: ArchiveUnits, name: String) -> Int {
    for (let i = 0; i < units.size(); i++) {
        let item = units.getOr(i, ArchiveUnit("", makeSourceNames()));
        if (item.name == name) { return i; }
    }
    return -1;
}

@private func directory(file: File, c: *Cursor, path: String, units: ArchiveUnits) -> Bool {
    if (number(file, c) != 441470021) { return false; } // ELP followed by 0x1a
    let version = number(file, c);
    let count = number(file, c);
    if ((version != 1 && version != 2) || count < 0 || count > 65536) { return false; }
    let keys = makeRecordKeys();
    for (let i = 0; i < count; i++) {
        let key = text(file, c, 1024);
        if (key == "" || !keys.add(key)) { return false; }
        let v = number(file, c);
        let flags = number(file, c);
        let n = number(file, c);
        if (flags < 0 || flags > 1 || n < 0 || n > c.end - c.pos) { return false; }
        let ir = startsWith(key, "ir/");
        if (!ir && !startsWith(key, "ast/")) {
            if (startsWith(key, "grammar/") || startsWith(key, "import/") || key == "semantic/ownership") {
                if (v != 1) { return false; }
            } else if (flags != 0) { return false; }
            if (!skip(file, c, n)) { return false; }
            continue;
        }
        let offset = 4;
        if (ir) { offset = 3; }
        let name = key[offset:len(key)];
        if (v != 1 || len(name) <= 2 || !endsWith(name, ".e") ||
            view(name).find("/") >= 0 || view(name).find("\\") >= 0) { return false; }
        let unit = joinPath(path, name);
        let index = archiveIndex(units, unit);
        let item = units.getOr(index, ArchiveUnit(unit, makeSourceNames()));
        if (index < 0 && !units.push(item)) { return false; }
        let payload = Cursor(c.pos, c.pos + n, 1000000);
        if (ir) {
            if (!image(file, &payload, item.imports)) { return false; }
        } else if (!syntaxNode(file, &payload, item.imports, 0)) { return false; }
        if (payload.pos != payload.end) { return false; }
        c.pos = payload.end;
    }
    return c.pos == c.end && file.readByte() == -1;
}

func readArchive(path: String, relative: String, units: ArchiveUnits) -> Bool {
    let size = fileSize(path);
    if (!size.ok || size.bytes > Int64(134217728)) { return false; }
    let file = openRead(path);
    if (!isOpen(file)) { return false; }
    let c = Cursor(0, Int(size.bytes), 0);
    let ok = directory(file, &c, relative, units);
    return file.close() && ok;
}
