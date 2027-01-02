import compiler.ast.Tree;
import compiler.ast.Schema;
import compiler.elp.Binary;
import compiler.elp.Package;
import std.strings;

// ELP positions are wider than AstSpan. Preserve them by one-based node ID,
// including positions for nodes introduced by the v1 enum upgrade.
struct WireSpan { let begin: UInt64; let end: UInt64; let line: UInt64; let column: UInt64; }
specialize WireSpans = std.SharedVector(WireSpan);
struct ElpTree { let tree: AstTree; let spans: WireSpans; let root: Int; let error: String; }

@private func wireTag(target: String) -> Int {
    if (target == "Text") { return 0; }
    if (target == "Integer") { return 1; }
    if (target == "Reference") { return 3; }
    return 2;
}

@private func fieldCount(rule: Slice(UInt8), start: Int) -> Int {
    let count = 0;
    for (let i = start; i < rule.size(); i++) {
        if (rule.byteAt(i) == 124) { count++; }
    }
    return count;
}

struct AstReader {
    let data: [UInt8;];
    let pos: Int;
    let end: Int;
    let remaining: Int;
    let error: String;
    let tree: AstTree;
    let spans: WireSpans;
}

@private func number(r: *AstReader, width: Int) -> UInt64 {
    if (r.end - r.pos < width) { r.error = "truncated integer"; return UInt64(0); }
    let n = UInt64(0);
    for (let i = width - 1; i >= 0; i--) {
        n = n * UInt64(256) + UInt64(r.data[r.pos + i]);
    }
    r.pos += width;
    return n;
}

@private func textValue(r: *AstReader, field: String, binary: Bool) -> AstValue {
    let n = number(r, 4);
    if (n > UInt64(r.end - r.pos)) { r.error = "truncated string"; return astText(field, ""); }
    let stop = r.pos + Int(n);
    let escaped = false;
    for (let i = r.pos; i < stop; i++) {
        if (Int(r.data[i]) == 0) { escaped = true; break; }
    }
    if (escaped && !binary) { r.error = "NUL in AST name"; return astText(field, ""); }
    let out = std.Vector(UInt8)();
    while (r.pos < stop) {
        let b = Int(r.data[r.pos]);
        r.pos += 1;
        if (escaped && (b == 0 || b == 92)) {
            out.appendByte(92);
            if (b == 0) { b = 48; }
        }
        out.appendByte(b);
    }
    if (escaped) { return AstValue(field, "BinaryText", out.toString(), 0, 0, 0); }
    return astText(field, out.toString());
}

@private func makeNode(r: *AstReader, kind: String, range: WireSpan, values: AstValues) -> Int {
    let span = AstSpan(0, 0, 0);
    if (range.end <= UInt64(2147483647)) { span = AstSpan(0, Int(range.begin), Int(range.end)); }
    let made = astMake(r.tree, kind, span, values);
    if (made.error != "") { r.error = made.error; return 0; }
    let spans = r.spans;
    if (!spans.push(range)) { r.error = "too many nodes"; return 0; }
    return made.id;
}

@private func readNode(r: *AstReader, depth: Int) -> Int {
    if (depth > 256) { r.error = "tree too deep"; return 0; }
    let full = textValue(r, "", false).text;
    if (r.error != "") { return 0; }
    if (!startsWith(full, "Elite.")) { r.error = "unknown AST kind"; return 0; }
    let kind = full[6:len(full)];
    let rule = view(astSchema(kind));
    if (rule.size() == 0) { r.error = "unknown kind: " + full; return 0; }
    let begin = number(r, 8);
    let end = number(r, 8);
    let line = number(r, 4);
    let column = number(r, 4);
    let count = number(r, 4);
    if (r.error != "") { return 0; }
    let oldParam = kind == "Parameter" && count == UInt64(3);
    let oldEnum = kind == "EnumDecl" && count == UInt64(2);
    if (oldParam || oldEnum) { count += UInt64(1); }
    let pos = rule.find("|") + 1;
    if (end < begin || count != UInt64(fieldCount(rule, pos))) { r.error = "invalid node " + full; return 0; }
    let values = makeAstValues();
    while (pos < rule.size()) {
        let spec = astRule(rule, pos);
        pos = spec.next;
        let key = spec.field;
        if ((oldParam && key == "modifiers") || (oldEnum && key == "underlying")) { continue; }
        let name = textValue(r, "", false).text;
        let tag = wireTag(spec.target);
        let actual = number(r, 4);
        let size = number(r, 4);
        if (r.error != "") { return 0; }
        if (name != key || actual != UInt64(tag)) { r.error = "incompatible field " + full + "." + key; return 0; }
        if (size > UInt64(r.remaining) || size > UInt64((r.end - r.pos) / 4)) {
            r.error = "invalid value count"; return 0;
        }
        r.remaining -= Int(size);
        for (let i = 0; i < Int(size); i++) {
            let value = astText(key, "");
            if (tag == 0) { value = textValue(r, key, true); }
            else if (tag == 1) { value = astInteger(key, Int64(number(r, 8))); }
            else if (tag == 3) {
                let domain = textValue(r, "", false).text;
                value = astReference(key, domain, number(r, 8));
            } else {
                let child = readNode(r, depth + 1);
                if (child == 0) { return 0; }
                if (oldEnum && key == "variants") {
                    let fields = makeAstValues();
                    fields.push(astChild("name", child));
                    let spans = r.spans;
                    let location = spans.getOr(child - 1, WireSpan(0, 0, 0, 0));
                    child = makeNode(r, "EnumCase", location, fields);
                }
                value = astChild(key, child);
            }
            if (r.error != "") { return 0; }
            if (!values.push(value)) { r.error = "tree too large"; return 0; }
        }
    }
    return makeNode(r, kind, WireSpan(begin, end, line, column), values);
}

func decodeAst(pkg: ElpPackage, row: ElpRecord) -> ElpTree {
    let data = pkg.bytes.state.data;
    if (pkg.error != "" || !startsWith(row.key, "ast/") || row.version != Int64(1) ||
        row.offset < 0 || row.length < 0 || row.length > len(data) - row.offset) {
        return ElpTree(astTree(), makeWireSpans(), 0, "invalid AST record");
    }
    let reader = AstReader(data, row.offset, row.offset + row.length, 1000000, "", astTree(), makeWireSpans());
    let root = readNode(&reader, 0);
    if (reader.error == "" && reader.pos != reader.end) { reader.error = "unexpected trailing bytes"; }
    if (reader.error != "") { return ElpTree(astTree(), makeWireSpans(), 0, reader.error); }
    return ElpTree(reader.tree, reader.spans, root, "");
}

// Append to a binary arena shared by all records in the new package.
struct AstWriter { let bytes: ElpBytes; let used: Int; let remaining: Int; }
func astWriter() -> AstWriter { return AstWriter(elpBytes(256), 0, 1000000); }

@private func reserveBytes(w: *AstWriter, count: Int) -> Bool {
    if (count < 0 || count > 134217728 - w.used) { return false; }
    let storage = w.bytes.state;
    let cap = len(storage.data);
    if (w.used + count <= cap) { return true; }
    while (cap < w.used + count) { cap *= 2; }
    let next = new UInt8[cap];
    for (let i = 0; i < w.used; i++) { next[i] = storage.data[i]; }
    delete[] storage.data;
    storage.data = next;
    return true;
}

@private func putNumber(w: *AstWriter, value: UInt64, width: Int) -> Bool {
    if (!reserveBytes(w, width)) { return false; }
    let n = value;
    let data = w.bytes.state.data;
    for (let i = 0; i < width; i++) {
        data[w.used] = UInt8(n % UInt64(256));
        w.used += 1;
        n = n / UInt64(256);
    }
    return n == UInt64(0);
}

@private func putText(w: *AstWriter, text: String, escaped: Bool = false) -> Bool {
    let size = len(text);
    if (escaped) {
        for (let i = 0; i < len(text); i++) {
            if (Int(text[i]) == 92) {
                i++;
                if (i >= len(text) || (Int(text[i]) != 48 && Int(text[i]) != 92)) { return false; }
                size--;
            }
        }
    }
    if (!putNumber(w, UInt64(size), 4) || !reserveBytes(w, size)) { return false; }
    let data = w.bytes.state.data;
    for (let i = 0; i < len(text); i++) {
        let b = Int(text[i]);
        if (escaped && b == 92) {
            i++;
            if (Int(text[i]) == 48) { b = 0; }
        }
        data[w.used] = UInt8(b);
        w.used += 1;
    }
    return true;
}

@private func sourceRange(image: ElpTree, id: Int) -> WireSpan {
    let node = astNode(image.tree, id);
    let spans = image.spans;
    let fallback = WireSpan(UInt64(node.span.begin), UInt64(node.span.end), 0, 0);
    let original = id;
    while (original > spans.size()) {
        let previous = astNode(image.tree, original).previous;
        if (previous <= 0 || previous >= original) { return fallback; }
        original = previous;
    }
    return spans.getOr(original - 1, fallback);
}

@private func writeNode(w: *AstWriter, image: ElpTree, id: Int, depth: Int) -> Bool {
    if (depth > 256) { return false; }
    let node = astNode(image.tree, id);
    let rule = view(astSchema(node.kind));
    if (rule.size() == 0 || node.count > w.remaining) { return false; }
    w.remaining -= node.count;
    let range = sourceRange(image, id);
    let pos = rule.find("|") + 1;
    if (range.begin > range.end || !putText(w, "Elite." + node.kind) ||
        !putNumber(w, range.begin, 8) || !putNumber(w, range.end, 8) ||
        !putNumber(w, range.line, 4) || !putNumber(w, range.column, 4) ||
        !putNumber(w, UInt64(fieldCount(rule, pos)), 4)) { return false; }
    let used = 0;
    while (pos < rule.size()) {
        let spec = astRule(rule, pos);
        pos = spec.next;
        let tag = wireTag(spec.target);
        let first = used;
        while (used < node.count && astAt(image.tree, id, used).field == spec.field) { used++; }
        if (!putText(w, spec.field) || !putNumber(w, UInt64(tag), 4) ||
            !putNumber(w, UInt64(used - first), 4)) { return false; }
        for (let i = first; i < used; i++) {
            let value = astAt(image.tree, id, i);
            if (tag == 0) {
                if (!putText(w, value.text, value.tag == "BinaryText")) { return false; }
            } else if (tag == 1) {
                if (!putNumber(w, UInt64(value.number), 8)) { return false; }
            } else if (tag == 2) {
                if (!writeNode(w, image, value.child, depth + 1)) { return false; }
            } else if (!putText(w, value.text) || !putNumber(w, value.symbol, 8)) { return false; }
        }
    }
    return used == node.count;
}

func encodeAst(w: *AstWriter, image: ElpTree) -> Bool {
    let start = w.used;
    w.remaining = 1000000;
    if (image.error == "" && writeNode(w, image, image.root, 0)) { return true; }
    w.used = start;
    return false;
}

func repackAst(pkg: ElpPackage, output: String) -> String {
    if (pkg.error != "") { return pkg.error; }
    let records = pkg.records;
    let result = makeElpRecords();
    let w = astWriter();
    for (let i = 0; i < records.size(); i++) {
        let row = records.getOr(i, emptyRecord());
        let start = w.used;
        if (startsWith(row.key, "ast/")) {
            let image = decodeAst(pkg, row);
            if (image.error != "") { return row.key + ": " + image.error; }
            if (!encodeAst(&w, image)) { return row.key + ": cannot encode AST"; }
        } else {
            if (!reserveBytes(&w, row.length)) { return "size limit exceeded"; }
            let data = w.bytes.state.data;
            for (let j = 0; j < row.length; j++) { data[start + j] = pkg.bytes.state.data[row.offset + j]; }
            w.used += row.length;
        }
        if (!result.push(ElpRecord(row.key, row.version, row.required, start, w.used - start))) {
            return "too many records";
        }
    }
    return writeElp(output, w.bytes.state.data, result);
}
