import std.strings;

// A lexical pass for source dependencies before the full parser is available.
struct SourceImport { let name: String; let start: Int; let next: Int; }

@private func initial(c: Int) -> Bool {
    return c == 95 || (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
}

@private func wordEnd(s: StringView, start: Int) -> Int {
    if (!initial(s.byteAt(start))) { return start; }
    let i = start + 1;
    while (i < s.size()) {
        let c = s.byteAt(i);
        if (!initial(c) && (c < 48 || c > 57)) { break; }
        i++;
    }
    return i;
}

@private func layoutEnd(s: StringView, start: Int) -> Int {
    let i = start;
    while (i < s.size()) {
        let c = s.byteAt(i);
        if (c == 47 && s.byteAt(i + 1) == 47) {
            while (i < s.size() && s.byteAt(i) != 10) { i++; }
        } else if (c == 32 || c == 9 || c == 13 || c == 10) { i++; }
        else { break; }
    }
    return i;
}

func nextImport(s: StringView, start: Int) -> SourceImport {
    let depth = 0;
    let i = start;
    while (i < s.size()) {
        i = layoutEnd(s, i);
        let c = s.byteAt(i);
        if (c == 34 || c == 39) {
            i++;
            while (i < s.size()) {
                let ch = s.byteAt(i);
                i++;
                if (ch == c) { break; }
                if (ch == 92) { i++; }
            }
            continue;
        }
        if (c == 123) { depth++; }
        if (c == 125 && depth > 0) { depth--; }
        if (!initial(c)) { i++; continue; }
        let token = i;
        i = wordEnd(s, i);
        if (depth != 0 || i - token != 6 || toString(s.subview(token, i)) != "import") { continue; }
        i = layoutEnd(s, i);
        let quoted = s.byteAt(i) == 34;
        if (quoted) { i++; }
        let begin = i;
        while (true) {
            let end = wordEnd(s, i);
            if (end == i) { return SourceImport("", token, i); }
            i = end;
            if (s.byteAt(i) != 46) { break; }
            i++;
        }
        let name = toString(s.subview(begin, i));
        if (quoted) {
            if (s.byteAt(i) != 34) { return SourceImport("", token, i); }
            i = layoutEnd(s, i + 1);
            if (s.byteAt(i) != 59) { return SourceImport("", token, i); }
            i++;
        }
        return SourceImport(name, begin, i);
    }
    return SourceImport("", -1, s.size());
}

// Archive import keys have no surrounding source tokens. Validate the entire
// spelling before converting dots to directory separators.
func validImportName(name: String) -> Bool {
    let text = view(name);
    let start = 0;
    while (start < text.size()) {
        let end = wordEnd(text, start);
        if (end == start) { return false; }
        if (end == text.size()) { return true; }
        if (text.byteAt(end) != 46) { return false; }
        start = end + 1;
    }
    return false;
}

func isObjectImport(bytes: StringView, dep: SourceImport) -> Bool {
    if (dep.name != "syntax" || bytes.byteAt(dep.start - 1) == 34) { return false; }
    let begin = layoutEnd(bytes, dep.next);
    return begin + 10 <= bytes.size() && bytes.subview(begin, begin + 10).toString() == "library.oo" &&
        bytes.byteAt(layoutEnd(bytes, begin + 10)) == 59;
}

// Keep offsets stable when handing the remaining imports to the base grammar.
func objectImports(text: String) -> String {
    let bytes = view(text);
    let cursor = 0;
    let result = text;
    while (cursor < bytes.size()) {
        let dep = nextImport(bytes, cursor);
        if (dep.start < 0) { break; }
        cursor = dep.next;
        if (isObjectImport(bytes, dep)) {
            result = result[0:dep.start] + "      " + result[cursor:len(result)];
        }
    }
    return result;
}
