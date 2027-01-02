import std.strings;
import std.fs;
import library.compiler.loader;
import compiler.elp.Package;
import compiler.parser.grammar.Variant;
import compiler.parser.grammar.Result;
import compiler.parser.grammar.Objects;

// A lexical pass for source dependencies before the full parser is available.
struct SourceImport { let name: String; let start: Int; let local: Bool; }
specialize SourceImports = std.SharedVector(SourceImport);
struct SyntaxSite { let name: String; let start: Int; let next: Int; let end: Int; let depth: Int; }
specialize SyntaxSites = std.SharedVector(SyntaxSite);

@private func initial(c: Int) -> Bool {
    return c == 95 || (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
}

@private func wordEnd(s: Slice(UInt8), start: Int) -> Int {
    if (!initial(s.byteAt(start))) { return start; }
    let i = start + 1;
    while (i < s.size()) {
        let c = s.byteAt(i);
        if (!initial(c) && (c < 48 || c > 57)) { break; }
        i++;
    }
    return i;
}

@private func layoutEnd(s: Slice(UInt8), start: Int) -> Int {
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

// Inspect only the archive directory here. Decode its rules during expansion.
@private func syntaxPackage(name: String, entry: String, file: String) -> Bool {
    if (name == variantGrammarName() || name == resultGrammarName() || name == objectGrammarName()) { return true; }
    if (entry == "" || startsWith(name, "std.")) { return false; }
    let main = canonicalPath(entry).path;
    let root = projectRoot(main);
    let dir = main;
    if (!isDirectory(main)) { dir = parentPath(main); }
    let parent = root;
    if (dir != root) { parent = parentPath(dir); }
    let archive = locateArchive(root, parentPath(file), parent, name);
    if (!endsWith(archive, ".elp")) { return false; }
    let pkg = readElp(archive);
    let grammar = false;
    let rules = false;
    for (let k = 0; k < pkg.records.size(); k++) {
        let key = pkg.records.getOr(k, emptyRecord()).key;
        if (startsWith(key, "grammar/")) { grammar = true; }
        if (key == "ast/rules.e") { rules = true; }
    }
    return grammar && rules;
}


// Return the first malformed import offset, or -1 on success.
func scanImports(s: Slice(UInt8), packages: SourceImports, sites: SyntaxSites, entry: String, file: String, localPackages: Bool = false) -> Int {
    let depth = 0;
    let i = 0;
    let boundary = true;
    // Conditional imports are resolved from the selected AST, after binding
    // template arguments. Keep the lexical scanner out of both arms.
    let conditional = -1;
    let quoteDepth = -1;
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
        if (c == 64 && conditional < 0) {
            let modifier = layoutEnd(s, i + 1);
            let end = wordEnd(s, modifier);
            if (toString(s[modifier:end]) == "comptime") {
                let branch = layoutEnd(s, end);
                let word = toString(s[branch:wordEnd(s, branch)]);
                if (word == "if" || word == "match" || word == "for") { conditional = depth; }
            }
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
            if (depth == quoteDepth) { quoteDepth = -1; }
            if (depth == conditional) {
                let next = layoutEnd(s, i + 1);
                if (toString(s[next:wordEnd(s, next)]) != "else") { conditional = -1; }
            }
        }
        if (!initial(c)) { i++; continue; }
        let token = i;
        i = wordEnd(s, i);
        // Quoted declarations describe other source units, not dependencies.
        if (quoteDepth >= 0) { continue; }
        if (i - token == 5 && toString(s[token:i]) == "quote" && s.byteAt(layoutEnd(s, i)) == 123) {
            quoteDepth = depth;
            continue;
        }
        if (i - token != 6 || toString(s[token:i]) != "import") { continue; }
        i = layoutEnd(s, i);
        let quoted = s.byteAt(i) == 34;
        if (quoted) { i++; }
        let begin = i;
        while (true) {
            let end = wordEnd(s, i);
            if (end == i) { return token; }
            i = end;
            if (s.byteAt(i) != 46) { break; }
            i++;
        }
        let name = toString(s[begin:i]);
        if (conditional >= 0) { continue; }
        if (!quoted && syntaxPackage(name, entry, file)) {
            i = layoutEnd(s, i);
            if (!standalone || s.byteAt(i) != 59) { return token; }
            i++;
            if (!sites.push(SyntaxSite(name, token, i, s.size(), depth))) { return token; }
            if (name == objectGrammarName()) {
                if (!packages.push(SourceImport(name, begin, depth != 0))) { return token; }
            }
            boundary = true;
            continue;
        }
        if (quoted) {
            if (s.byteAt(i) != 34) { return token; }
            i = layoutEnd(s, i + 1);
            if (s.byteAt(i) != 59) { return token; }
            i++;
        }
        if (depth != 0 && !localPackages) { continue; }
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
