import compiler.parser.grammar.Reader;
import compiler.source;
import std.strings;

@private func hexDigit(c: Int) -> Int {
    if (c >= 48 && c <= 57) { return c - 48; }
    if (c >= 65 && c <= 70) { return c - 55; }
    if (c >= 97 && c <= 102) { return c - 87; }
    return -1;
}

struct SdfByte { let value: Int; let next: Int; }

func decodeByte(text: StringView, i: Int) -> SdfByte {
    let c = text.byteAt(i);
    if (c != 92) { return SdfByte(c, i + 1); }
    let escaped = text.byteAt(i + 1);
    if (escaped == 110) { return SdfByte(10, i + 2); }
    if (escaped == 114) { return SdfByte(13, i + 2); }
    if (escaped == 116) { return SdfByte(9, i + 2); }
    if (escaped != 120) { return SdfByte(escaped, i + 2); }
    if (i + 4 >= text.size()) { return SdfByte(-2, i + 4); }
    let hi = hexDigit(text.byteAt(i + 2));
    let lo = hexDigit(text.byteAt(i + 3));
    if (hi < 0 || lo < 0) { return SdfByte(-1, i + 4); }
    return SdfByte(hi * 16 + lo, i + 4);
}

@private func checkBytes(token: String) -> String {
    let text = view(token);
    let range = text.byteAt(0) == 91;
    if (!range && text.byteAt(0) != 34) { return ""; }
    let i = 1;
    while (i < text.size() - 1) {
        let first = decodeByte(text, i);
        if (first.value == -2) { return "Incomplete hex escape"; }
        if (first.value < 0) { return "Invalid hex escape"; }
        i = first.next;
        if (range && i + 2 < text.size() && text.byteAt(i) == 45) {
            let last = decodeByte(text, i + 1);
            if (last.value == -2) { return "Incomplete hex escape"; }
            if (last.value < 0) { return "Invalid hex escape"; }
            if (last.value < first.value) { return "reversed character range"; }
            i = last.next;
        }
    }
    return "";
}

func checkLine(w: SdfWords, line: SdfLine) -> String {
    let start = line.first;
    let end = line.limit;
    if (line.section == "restrictions") {
        if (end - start != 3 || w.getOr(start + 1, "") != "-/-") { return "expected Sort -/- [characters]"; }
        let token = w.getOr(start + 2, "");
        if (!startsWith(token, "[")) { return "expected character class"; }
        return checkBytes(token);
    }
    if (line.section == "priorities") {
        let i = start;
        while (i < end) {
            if (w.getOr(i, "") == "{") {
                if (i + 2 >= end || w.getOr(i + 2, "") != "}") { return "expected {Sort.Constructor}"; }
                if (find(view(w.getOr(i + 1, "")), ".") < 0) { return "expected Sort.Constructor"; }
                i += 3;
            } else { i++; }
            if (i == end) { break; }
            if (w.getOr(i, "") != ">" || i + 1 == end) { return "expected > and lower priority"; }
            i++;
        }
        return "";
    }
    if (end - start < 2 || w.getOr(start + 1, "") != "=") { return "expected Sort.Constructor = ..."; }
    if (w.getOr(end - 1, "") == "}") {
        let open = end - 2;
        while (open >= start && w.getOr(open, "") != "{") { open--; }
        if (open < start) { return "missing {"; }
        for (let j = open + 1; j < end - 1; j++) {
            let attr = w.getOr(j, "");
            if (attr == "group" && j + 1 < end - 1) { j++; continue; }
            if (attr == "reject") {
                if (line.section != "lex" || open != start + 3 || !startsWith(w.getOr(start + 2, ""), "\"")) {
                    return "reject requires a single lexical literal";
                }
                continue;
            }
            if (attr != "," && attr != "left" && attr != "right" && attr != "non-assoc"
                && attr != "bracket" && attr != "recover") { return "unknown attribute " + attr; }
        }
        end = open;
    }
    for (let i = start + 2; i < end; i++) {
        let token = w.getOr(i, "");
        if (token == "{") {
            let op = w.getOr(i + 4, "");
            if (i + 4 >= end || !startsWith(w.getOr(i + 2, ""), "\"") || w.getOr(i + 3, "") != "}"
                || (op != "+" && op != "*")) { return "expected a separated list with a quoted separator"; }
        }
        let error = checkBytes(token);
        if (error != "") { return error; }
    }
    return "";
}

func hexError(message: String) -> Bool {
    return message == "Incomplete hex escape" || message == "Invalid hex escape";
}

func validateSdf(file: SourceFile, m: SdfModule) -> String {
    if (m.error != "") { return m.error; }
    let lines = m.lines;
    for (let i = 0; i < lines.size(); i++) {
        let line = lines.getOr(i, SdfLine("", 0, 0, 0, 0));
        let error = checkLine(m.words, line);
        if (hexError(error)) { return error; }
        if (error != "") {
            return formatLocation(file, locate(file, line.start)) + " (" + m.name + "): " + error;
        }
    }
    return "";
}
