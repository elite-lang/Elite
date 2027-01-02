import compiler.source;
import std.strings;

specialize SdfNames = std.Set(String);
specialize SdfWords = std.Vector(String);

// Each declaration owns a half-open range of tokens in the module's word pool.
struct SdfLine {
    let section: String;
    let start: Int;
    let end: Int;
    let first: Int;
    let limit: Int;
}
specialize SdfLines = std.Vector(SdfLine);

specialize ImportLocations = std.Map(String, Int);
struct SdfModule {
    let file: SourceFile;
    let header: Int;
    let headerEnd: Int;
    let startAt: Int;
    let startEnd: Int;
    let importAt: ImportLocations;
    let name: String;
    let imports: SdfNames;
    let starts: SdfWords;
    let sorts: SdfNames;
    let lines: SdfLines;
    let words: SdfWords;
    let error: String;
}

@private func wordByte(c: Int) -> Bool {
    return (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
        || (c >= 48 && c <= 57) || c == 95 || c == 45;
}

@private func tokenize(s: StringView, begin: Int, end: Int, words: SdfWords) -> SdfLine {
    let first = words.size();
    let start = begin;
    let last = begin;
    let i = begin;
    while (i < end) {
        let c = s.byteAt(i);
        if (c == 32 || (c >= 9 && c <= 13)) { i++; continue; }
        if (c == 47 && s.byteAt(i + 1) == 47) { break; }
        let token = i;
        if (first == words.size()) { start = token; }
        i++;
        if (c == 34 || c == 91) {
            let close = c;
            if (c == 91) { close = 93; }
            while (i < end && s.byteAt(i) != close) {
                if (s.byteAt(i) == 92) { i++; }
                i++;
            }
            if (i >= end) {
                return SdfLine("unterminated literal or character class", token, end, first, first);
            }
            i++;
        } else if (wordByte(c)) {
            while (i < end) {
                let next = s.byteAt(i);
                if (!wordByte(next) && next != 46 && next != 47) { break; }
                i++;
            }
        }
        if (!words.push(toString(s.subview(token, i)))) {
            return SdfLine("too many tokens", token, end, first, first);
        }
        last = i;
    }
    return SdfLine("", start, last, first, words.size());
}

func readSdf(file: SourceFile) -> SdfModule {
    let importAt = makeImportLocations();
    let header = 0;
    let headerEnd = 0;
    let startEnd = 0;
    let startAt = 0;
    let imports = makeSdfNames();
    let sorts = makeSdfNames();
    let starts = makeSdfWords();
    let words = makeSdfWords();
    let lines = makeSdfLines();
    let name = "";
    let section = "";
    let braced = false;
    let declaration = file;
    let text = view(file.text);
    let begin = 0;
    let at = 0;
    let error = "";
    while (begin < text.size()) {
        let end = begin;
        while (end < text.size() && text.byteAt(end) != 10) { end++; }
        let line = tokenize(text, begin, end, words);
        begin = end + 1;
        at = line.start;
        if (line.section != "") { error = line.section; break; }
        let i = line.first;
        if (i == line.limit) { continue; }
        let head = words.getOr(i, "");
        if (name == "") {
            braced = i + 3 == line.limit && words.getOr(i + 2, "") == "{";
            if (head != "syntax" || (!braced && i + 2 != line.limit)) { error = "expected module name"; break; }
            header = at;
            headerEnd = line.end;
            name = words.getOr(i + 1, "");
            continue;
        }
        if (braced && head == "}" && i + 1 == line.limit) {
            // Binding discovery must not read the following Elite declarations.
            declaration = indexSource(file.path, text.subview(0, line.end).toString());
            braced = false;
            break;
        }
        if (head == "bind") {
            let action = words.getOr(i + 1, "");
            if (i + 3 > line.limit || (action != "node" && action != "ir" && action != "semantic")) {
                error = "invalid syntax binding";
                break;
            }
            continue;
        }
        if (head == "use" || head == "sorts" || head == "start" || head == "rules" ||
            head == "tokens" || head == "priorities" || head == "restrictions") {
            section = head;
            if (head == "use") { section = "imports"; }
            if (head == "start") { section = "start-symbols"; }
            if (head == "tokens") { section = "lex"; }
            if (head == "rules") { section = "syntax"; }
            i++;
        }
        if (i == line.limit) { continue; }
        if (section == "imports" || section == "sorts" || section == "start-symbols") {
            if (section == "start-symbols") { startAt = at; startEnd = line.end; }
            for (let k = i; k < line.limit; k++) {
                let item = words.getOr(k, "");
                if (section == "imports") {
                    if (imports.add(item)) { importAt.put(item, at); }
                } else if (section == "sorts") { sorts.add(item); }
                else if (!starts.push(item)) { error = "too many starts"; break; }
            }
            if (error != "") { break; }
            continue;
        }
        let lhs = words.getOr(i, "");
        if (section != "syntax" && section != "lex" && section != "priorities" && section != "restrictions") {
            error = "unexpected declaration " + lhs;
            break;
        }
        if (section == "lex" && lhs != "LAYOUT" && i + 1 < line.limit && words.getOr(i + 1, "") == "=") {
            sorts.add(lhs);
        }
        if (!lines.push(SdfLine(section, at, line.end, i, line.limit))) { error = "too many declarations"; break; }
    }
    if (braced && error == "") { error = "unclosed syntax declaration"; }
    if (name == "" && error == "") { error = "empty module"; }
    if (error != "") {
        let owner = name;
        if (owner == "") { owner = "<module>"; }
        error = formatLocation(file, locate(file, at)) + " (" + owner + "): " + error;
    }
    return SdfModule(declaration, header, headerEnd, startAt, startEnd, importAt, name, imports, starts, sorts, lines, words, error);
}
