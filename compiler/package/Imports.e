import std.strings;

// A lexical pass for source dependencies before the full parser is available.
struct SourceImport { let name: String; let start: Int; let local: Bool; }
specialize SourceImports = std.Vector(SourceImport);
struct SyntaxSite { let name: String; let start: Int; let next: Int; let end: Int; let depth: Int; }
specialize SyntaxSites = std.Vector(SyntaxSite);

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

// Both scans must agree on the distinction between ordinary and syntax imports.
// Return the first malformed import offset, or -1 on success.
func scanImports(s: StringView, packages: SourceImports, sites: SyntaxSites, localPackages: Bool = false) -> Int {
    let depth = 0;
    let i = 0;
    let boundary = true;
    while (i < s.size()) {
        i = layoutEnd(s, i);
        let c = s.byteAt(i);
        let standalone = boundary;
        boundary = c == 59 || c == 123 || c == 125;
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
        if (c == 125 && depth > 0) {
            for (let j = sites.size() - 1; j >= 0; j--) {
                let site = sites.getOr(j, SyntaxSite("", 0, 0, 0, 0));
                if (site.depth < depth) { break; }
                if (site.depth == depth && site.end == s.size()) {
                    sites.set(j, SyntaxSite(site.name, site.start, site.next, i, depth));
                }
            }
            depth--;
        }
        if (!initial(c)) { i++; continue; }
        let token = i;
        i = wordEnd(s, i);
        if (i - token != 6 || toString(s.subview(token, i)) != "import") { continue; }
        i = layoutEnd(s, i);
        let quoted = s.byteAt(i) == 34;
        if (quoted) { i++; }
        // Stage 0 loads syntax extensions separately from source packages.
        // Keep ordinary imports of syntax, syntax.foo and "syntax" intact.
        let extension = false;
        if (!quoted && toString(s.subview(i, wordEnd(s, i))) == "syntax") {
            let path = layoutEnd(s, i + 6);
            if (initial(s.byteAt(path))) { extension = true; i = path; }
        }
        if (depth != 0 && !extension && !localPackages) {
            if (quoted) { i--; }
            continue;
        }
        let begin = i;
        while (true) {
            let end = wordEnd(s, i);
            if (end == i) { return token; }
            i = end;
            if (s.byteAt(i) != 46) { break; }
            i++;
        }
        let name = toString(s.subview(begin, i));
        if (extension) {
            i = layoutEnd(s, i);
            if (!standalone || s.byteAt(i) != 59) { return token; }
            i++;
            if (!sites.push(SyntaxSite(name, token, i, s.size(), depth))) { return token; }
            boundary = true;
            continue;
        }
        if (quoted) {
            if (s.byteAt(i) != 34) { return token; }
            i = layoutEnd(s, i + 1);
            if (s.byteAt(i) != 59) { return token; }
            i++;
        }
        // Local inference is enabled by the statement checker and does not
        // need to be loaded as a module-wide policy.
        if (depth != 0 && name == "inference") { continue; }
        if (!packages.push(SourceImport(name, begin, depth != 0))) { return token; }
        boundary = quoted;
    }
    return -1;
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
