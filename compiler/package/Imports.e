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

func validImportName(name: String) -> Bool {
    let s = view(name);
    let i = 0;
    while (i < s.size()) {
        let stop = wordEnd(s, i);
        if (stop == i) { return false; }
        if (stop == s.size()) { return true; }
        if (s.byteAt(stop) != 46) { return false; }
        i = stop + 1;
    }
    return false;
}
