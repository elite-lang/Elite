import compiler.parser.grammar.Lower;
import std.bitset;
import compiler.parser.grammar.Reader;
import std.strings;

// Length prefixes disambiguate spaces, quotes and escaped characters.
func dumpSdf(m: SdfModule) -> String {
    let out = std.Vector(UInt8)();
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

@private func dumpRules(out: std.Vector(UInt8), rules: SdfRules, tag: String) -> Void {
    for (let i = 0; i < rules.size(); i++) {
        let r = sdfRuleAt(rules, i);
        out.append("\n" + tag + " " + r.loc.moduleName + "@" + toString(r.loc.start) + "-" + toString(r.loc.end) + " " + r.sort + " " + r.ctor + " " + r.group + " " + r.assoc);
        if (r.lexical) { out.append(" lex"); }
        if (r.bracket) { out.append(" bracket"); }
        if (r.expected != "") { out.append(" expected=" + r.expected); }
        out.append(" =");
        for (let j = 0; j < r.rhs.size(); j++) {
            let sym = r.rhs.getOr(j, reference(""));
            if (sym.sort != "") { out.append(" " + sym.sort); continue; }
            out.append(" [");
            for (let b = 0; b < 256; b++) {
                if (sym.bytes.contains(b)) { out.append(toString(b) + ","); }
            }
            out.append("]");
            if (sym.insertable != 0) { out.append("!"); }
        }
    }
}

@private func dumpKeys(out: std.Vector(UInt8), keys: SdfNames, tag: String) -> Void {
    for (let i = 0; i < keys.size(); i++) { out.append("\n" + tag + " " + keys.getOr(i, "")); }
}

func dumpTable(t: SdfTable) -> String {
    let out = std.Vector(UInt8)();
    out.append("rules " + toString(t.rules.size()));
    dumpRules(out, t.rules, "rule");
    dumpRules(out, t.repairs, "repair");
    dumpKeys(out, t.rejected, "reject");
    dumpKeys(out, t.forbidden, "forbid");
    dumpKeys(out, t.tighter, "priority");
    return out.toString();
}
