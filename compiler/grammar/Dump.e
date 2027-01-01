import compiler.grammar.Reader;
import std.strings;

// Length prefixes disambiguate spaces, quotes and escaped characters.
func dumpSdf(m: SdfModule) -> String {
    let out = stringBuilder();
    let imports = m.imports;
    let starts = m.starts;
    let sorts = m.sorts;
    let lines = m.lines;
    let words = m.words;
    out.append("module " + m.name);
    for (let i = 0; i < imports.size(); i++) { out.append("\nimport " + imports.getOr(i, "")); }
    for (let i = 0; i < starts.size(); i++) { out.append("\nstart " + starts.getOr(i, "")); }
    for (let i = 0; i < sorts.size(); i++) { out.append("\nsort " + sorts.getOr(i, "")); }
    for (let i = 0; i < lines.size(); i++) {
        let line = lines.getOr(i, SdfLine("", 0, 0, 0, 0));
        out.append("\n" + toString(line.start) + "-" + toString(line.end) + " " + line.section);
        for (let j = line.first; j < line.limit; j++) {
            let word = words.getOr(j, "");
            out.append(" " + toString(len(word)) + ":" + word);
        }
    }
    return toString(out);
}
