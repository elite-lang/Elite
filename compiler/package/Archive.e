import compiler.package.Imports;
import compiler.package.Sources;
import std.fs;
import std.io;
import std.strings;

// Optionally retain scalar export declarations for semantic checks. No IR or syntax is executed.
struct ArchiveUnit { let name: String; let imports: SourceNames; let declarations: SourceNames; }
specialize ArchiveUnits = std.SharedVector(ArchiveUnit);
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
    let out = std.Vector(UInt8)();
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

// Read the scalar subset of src/IR/Binary/Codec.cpp. Walk the graph in
// wire order, retaining only the metadata needed to check bindings.
struct WireNode { let tag: String; let type: String; let params: SourceNames; }
specialize WireNodes = std.SharedVector(WireNode);
specialize WireIds = std.Set(Int);
struct ImageReader {
    let file: File;
    let cursor: *Cursor;
    let nodes: WireNodes;
    let local: WireIds;
    let defined: WireIds;
    let published: WireIds;
}

@private func scalar(tag: String, bits: Int, sign: Int) -> String {
    if (tag == "FloatType") {
        if (bits == 32) { return "Float32"; }
        if (bits == 64) { return "Float"; }
        return "";
    }
    if (bits != 8 && bits != 16 && bits != 32 && bits != 64) { return ""; }
    if (sign == 0) { return "UInt" + toString(bits); }
    if (sign != 1) { return ""; }
    if (bits == 32) { return "Int"; }
    return "Int" + toString(bits);
}

// r = node reference, l = list of references, w = u32, d = u64, s = string.
@private func wireFields(tag: String) -> String {
    if (tag == "Self") { return ""; }
    if (tag == "Import") { return "s"; }
    if (tag == "ParameterSymbol" || tag == "LocalSymbol") { return "rsrw"; }
    if (tag == "BlockStmt") { return "ll"; }
    if (tag == "ReturnStmt") { return "rrl"; }
    if (tag == "VariableDeclStmt" || tag == "LoadExpr") { return "rr"; }
    if (tag == "ParameterRefExpr" || tag == "LocalRefExpr" || tag == "ExprStmt" ||
        tag == "VoidExpr" || tag == "FunctionRefExpr") { return "r"; }
    if (tag == "BinaryExpr" || tag == "CompareExpr" || tag == "LogicalExpr") { return "rwrr"; }
    if (tag == "UnaryExpr" || tag == "ConversionExpr") { return "rwr"; }
    if (tag == "AssignExpr" || tag == "IfStmt" || tag == "ConditionalExpr") { return "rrr"; }
    if (tag == "DirectCallExpr") { return "rll"; }
    if (tag == "IntegerConstant" || tag == "UnsignedConstant" || tag == "FloatConstant") { return "rd"; }
    if (tag == "BoolConstant") { return "rw"; }
    if (tag == "StringConstant") { return "rs"; }
    return "?";
}

@private func wireList(reader: ImageReader, depth: Int) -> Bool {
    let n = number(reader.file, reader.cursor);
    if (n < 0 || n > 1000000) { return false; }
    for (let i = 0; i < n; i++) {
        if (wireRef(reader, depth) <= 0) { return false; }
    }
    return true;
}

@private func wireRef(reader: ImageReader, depth: Int) -> Int {
    let file = reader.file;
    let c = reader.cursor;
    let id = number(file, c);
    if (id < 0 || id > reader.nodes.size() || depth > 256) { return -1; }
    let empty = WireNode("", "", makeSourceNames());
    if (id < reader.nodes.size()) {
        let existing = reader.nodes.getOr(id, empty);
        if (id != 0 && existing.tag == "") { return -1; }
        return id;
    }
    if (id > 1000000 || !skip(file, c, 8)) { return -1; }
    let tag = text(file, c, 64);
    if (tag == "" || !reader.nodes.push(empty)) { return -1; }
    let ty = "";
    let params = makeSourceNames();
    if (tag == "Void" || tag == "String" || tag == "Bool") { ty = tag; }
    else if (tag == "IntegerType" || tag == "FloatType") {
        let bits = number(file, c);
        let sign = 0;
        if (tag == "IntegerType") { sign = number(file, c); }
        ty = scalar(tag, bits, sign);
        if (ty == "") { return -1; }
    } else if (tag == "FunctionType") {
        let count = number(file, c);
        if (count < 0 || count > 65536) { return -1; }
        for (let i = 0; i <= count; i++) {
            let ref = wireRef(reader, depth + 1);
            let field = reader.nodes.getOr(ref, empty);
            if (field.type == "" || field.tag == "Function" || field.tag == "FunctionType") { return -1; }
            if (i == count) { ty = field.type; }
            else if (field.type == "Void" || !params.push(field.type)) { return -1; }
        }
        let convention = number(file, c);
        if (convention < 0 || convention > 1) { return -1; }
    } else if (tag == "Module") {
        if (depth != 0) { return -1; }
        let owner = reader.nodes.getOr(wireRef(reader, 1), empty);
        if (owner.tag != "Self") { return -1; }
        let members = number(file, c);
        if (members < 0 || members > 1000000) { return -1; }
        for (let i = 0; i < members; i++) {
            let next = reader.nodes.size();
            let member = wireRef(reader, 1);
            let decl = reader.nodes.getOr(member, empty);
            if (member != next || decl.tag != "FunctionDecl") { return -1; }
        }
    } else if (tag == "FunctionDecl") {
        if (depth != 1) { return -1; }
        let fn = wireRef(reader, 2);
        if (!reader.local.contains(fn) || !reader.defined.add(fn) || !wireList(reader, 2)
            || wireRef(reader, 2) < 0) { return -1; }
        let visible = number(file, c);
        if (visible < 0 || visible > 1 || number(file, c) != 0) { return -1; }
        if (visible == 1) { reader.published.add(fn); }
    } else if (tag == "Function") {
        let owner = reader.nodes.getOr(wireRef(reader, depth + 1), empty);
        if (owner.tag == "Self") { reader.local.add(id); }
        else if (owner.tag != "Import") { return -1; }
        if (text(file, c, 65536) == "") { return -1; }
        let sig = reader.nodes.getOr(wireRef(reader, depth + 1), empty);
        if (sig.tag != "FunctionType" || wireRef(reader, depth + 1) != 0) { return -1; }
        ty = sig.type;
        params = sig.params;
    } else {
        let fields = wireFields(tag);
        if (fields == "?") { return -1; }
        for (let i = 0; i < len(fields); i++) {
            let op = fields[i:i+1];
            if (op == "r") { if (wireRef(reader, depth + 1) < 0) { return -1; } }
            else if (op == "l") { if (!wireList(reader, depth + 1)) { return -1; } }
            else if (op == "s") { if (!skip(file, c, number(file, c))) { return -1; } }
            else if (op == "d") { if (!skip(file, c, 8)) { return -1; } }
            else if (!skip(file, c, 4)) { return -1; }
        }
    }
    if (!reader.nodes.set(id, WireNode(tag, ty, params))) { return -1; }
    return id;
}

@private func wireName(name: String) -> Bool {
    return validImportName(name) && view(name).find(".") < 0;
}

@private func bindings(file: File, c: *Cursor, declarations: SourceNames) -> Bool {
    let reader = ImageReader(file, c, makeWireNodes(), makeWireIds(), makeWireIds(), makeWireIds());
    let empty = WireNode("", "", makeSourceNames());
    reader.nodes.push(empty);
    let root = wireRef(reader, 0);
    let moduleNode = reader.nodes.getOr(root, empty);
    // No host-only declarations in this subset.
    if (moduleNode.tag != "Module" || number(file, c) != 0) { return false; }
    let count = number(file, c);
    if (count < 0 || count > 1000000) { return false; }
    for (let i = 0; i < count; i++) {
        let name = text(file, c, 1024);
        let symbol = number(file, c);
        let fn = reader.nodes.getOr(symbol, empty);
        let exported = number(file, c);
        let host = number(file, c);
        let n = number(file, c);
        if (!reader.defined.contains(symbol) || (exported == 1 && !reader.published.contains(symbol))) { return false; }
        if (!wireName(name) || fn.tag != "Function" || exported < 0 || exported > 1 ||
            host != 0 || n != fn.params.size()) { return false; }
        let line = std.Vector(UInt8)();
        line.append("func " + name + "(");
        for (let j = 0; j < n; j++) {
            let param = text(file, c, 1024);
            if (!wireName(param) || number(file, c) != 0) { return false; }
            let ty = reader.nodes.getOr(number(file, c), empty);
            if (ty.type != fn.params.getOr(j, "") || ty.tag == "Function" ||
                ty.tag == "FunctionType" || number(file, c) != 0) { return false; }
            if (j > 0) { line.append(", "); }
            line.append(param + ": " + ty.type);
        }
        line.append(") -> " + fn.type + ";\n");
        if (exported == 1 && !declarations.push(line.toString())) { return false; }
    }
    return skip(file, c, 4) && c.pos == c.end;
}

@private func image(file: File, c: *Cursor, names: SourceNames, declarations: SourceNames, semantic: Bool) -> Bool {
    if (number(file, c) != 827476293) { return false; } // EIR1
    let count = number(file, c);
    if (count < 0 || count > 1000000 || count > (c.end - c.pos) / 4) { return false; }
    for (let i = 0; i < count; i++) {
        if (!addImport(names, text(file, c, c.end))) { return false; }
    }
    if (semantic) { return bindings(file, c, declarations); }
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

func archiveUnitIndex(units: ArchiveUnits, name: String) -> Int {
    for (let i = 0; i < units.size(); i++) {
        let item = units.getOr(i, ArchiveUnit("", makeSourceNames(), makeSourceNames()));
        if (item.name == name) { return i; }
    }
    return -1;
}

@private func directory(file: File, c: *Cursor, path: String, units: ArchiveUnits, semantic: Bool) -> Bool {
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
        let index = archiveUnitIndex(units, unit);
        let item = units.getOr(index, ArchiveUnit(unit, makeSourceNames(), makeSourceNames()));
        if (index < 0 && !units.push(item)) { return false; }
        let payload = Cursor(c.pos, c.pos + n, 1000000);
        if (ir) {
            if (!image(file, &payload, item.imports, item.declarations, semantic)) { return false; }
        } else if (semantic || !syntaxNode(file, &payload, item.imports, 0)) { return false; }
        if (payload.pos != payload.end) { return false; }
        c.pos = payload.end;
    }
    return c.pos == c.end && file.readByte() == -1;
}

func readArchive(path: String, relative: String, units: ArchiveUnits, semantic: Bool) -> Bool {
    let size = fileSize(path);
    if (!size.ok || size.bytes > Int64(134217728)) { return false; }
    let file = openRead(path);
    if (!isOpen(file)) { return false; }
    let c = Cursor(0, Int(size.bytes), 0);
    let ok = directory(file, &c, relative, units, semantic);
    return file.close() && ok;
}
