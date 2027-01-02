import compiler.parser.grammar.Reader;
import compiler.parser.grammar.Validate;
import compiler.parser.grammar.Link;
import std.strings;
import std.bitset;

struct SdfSymbol { let sort: String; let bytes: BitSet; let insertable: Int; }
specialize SdfSymbols = std.SharedVector(SdfSymbol);
struct SdfOrigin { let moduleName: String; let start: Int; let end: Int; }
struct SdfRule {
    let sort: String;
    let ctor: String;
    let loc: SdfOrigin;
    let rhs: SdfSymbols;
    let lexical: Bool;
    let group: String;
    let assoc: String;
    let bracket: Bool;
    let expected: String;
}
specialize SdfRules = std.SharedVector(SdfRule);
struct SdfTable {
    let rules: SdfRules;
    let repairs: SdfRules;
    let constructors: SdfNames;
    let rejected: SdfNames;
    let forbidden: SdfNames;
    let tighter: SdfNames;
}
func makeSdfTable() -> SdfTable {
    return SdfTable(makeSdfRules(), makeSdfRules(), makeSdfNames(), makeSdfNames(), makeSdfNames(), makeSdfNames());
}

func reference(name: String) -> SdfSymbol { return SdfSymbol(name, bitSet(0), 0); }
func auxiliary(t: SdfTable, sort: String, loc: SdfOrigin, rhs: SdfSymbols) -> Void {
    t.rules.push(SdfRule(sort, "", loc, rhs, false, "", "", false, ""));
}

func characterSet(token: String) -> BitSet {
    let s = view(token);
    let bits = bitSet(256);
    let i = 1;
    while (i < s.size() - 1) {
        let first = decodeByte(s, i);
        i = first.next;
        let end = first.value;
        if (i + 2 < s.size() && s.byteAt(i) == 45) {
            let last = decodeByte(s, i + 1);
            end = last.value;
            i = last.next;
        }
        for (let b = first.value; b <= end; b++) { bits.add(b); }
    }
    return bits;
}

// Numeric byte sequences preserve embedded zeros in rejected literals.
@private func literal(rhs: SdfSymbols, token: String, punctuation: Bool) -> String {
    let s = view(token);
    let key = "";
    let i = 1;
    while (i < s.size() - 1) {
        let b = decodeByte(s, i);
        let c = b.value;
        let insert = 0;
        if (punctuation && i == 1 && b.next == s.size() - 1
            && (c == 44 || c == 59 || c == 58 || c == 41 || c == 93 || c == 125)) { insert = c; }
        let bits = bitSet(256);
        bits.add(c);
        rhs.push(SdfSymbol("", bits, insert));
        key = key + " " + toString(c);
        i = b.next;
    }
    return key;
}

@private func appendSymbols(rhs: SdfSymbols, part: SdfSymbols) -> Void {
    for (let i = 0; i < part.size(); i++) { rhs.push(part.getOr(i, reference(""))); }
}

@private func repetition(t: SdfTable, loc: SdfOrigin, layout: String, part: SdfSymbols,
                         sep: SdfSymbols, op: String, punct: Bool) -> SdfSymbol {
    let prefix = "#repeat.";
    if (punct) { prefix = "#punct."; }
    let name = prefix + toString(t.rules.size());
    if (op != "+") { auxiliary(t, name, loc, makeSdfSymbols()); }
    let list = name;
    if (op == "*") {
        list = name + ".plus";
        let first = makeSdfSymbols();
        first.push(reference(list));
        auxiliary(t, name, loc, first);
    }
    auxiliary(t, list, loc, part);
    if (op != "?") {
        let more = makeSdfSymbols();
        more.push(reference(list));
        if (layout != "") { more.push(reference(layout)); }
        appendSymbols(more, sep);
        if (layout != "" && sep.size() > 0) { more.push(reference(layout)); }
        appendSymbols(more, part);
        auxiliary(t, list, loc, more);
    }
    return reference(name);
}

func lowerProduction(scope: SdfScope, t: SdfTable, m: SdfModule, line: SdfLine, loc: SdfOrigin) -> String {
    let w = m.words;
    let lex = line.section == "lex";
    let lhs = w.getOr(line.first, "");
    let ctor = "";
    if (!lex && lastDot(lhs) >= 0) {
        ctor = afterDotName(lhs);
        lhs = beforeDot(lhs);
    }
    let sort = "#space." + m.name;
    if (lhs != "LAYOUT") {
        let result = resolveSort(scope, m, lhs);
        if (result.error != "") { return result.error; }
        sort = result.name;
    }
    let layout = "";
    if (!lex) { layout = "#layout." + beforeDot(sort); }
    let group = "";
    if (ctor != "") {
        group = sort + "." + ctor;
        if (t.constructors.contains(group)) { return "duplicate constructor " + group; }
        t.constructors.add(group);
    }
    let end = line.limit;
    let assoc = "";
    let bracket = false;
    let recover = false;
    let reject = false;
    if (w.getOr(end - 1, "") == "}") {
        end--;
        while (w.getOr(end, "") != "{") { end--; }
        for (let j = end + 1; j < line.limit - 1; j++) {
            let attr = w.getOr(j, "");
            if (attr == "group") { j++; group = w.getOr(j, ""); }
            else if (attr == "bracket") { bracket = true; }
            else if (attr == "recover") { recover = true; }
            else if (attr == "reject") { reject = true; }
            else if (attr != ",") { assoc = attr; }
        }
    }
    let rhs = makeSdfSymbols();
    let afterEmbed = false;
    for (let i = line.first + 2; i < end; i++) {
        let token = w.getOr(i, "");
        let embedded = token == "embed" && i + 3 < end && w.getOr(i + 1, "") == "(" && w.getOr(i + 3, "") == ")";
        if (!lex && i > line.first + 2 && !embedded && !afterEmbed) { rhs.push(reference(layout)); }
        afterEmbed = embedded;
        let part = makeSdfSymbols();
        let sep = makeSdfSymbols();
        let punct = startsWith(token, "\"");
        if (punct) {
            let key = literal(part, token, !lex);
            if (reject) { t.rejected.add(sort + key); return ""; }
        } else if (startsWith(token, "[")) {
            part.push(SdfSymbol("", characterSet(token), 0));
        } else {
            let name = token;
            if (embedded) { name = w.getOr(i + 2, ""); }
            if (token == "{") {
                name = w.getOr(i + 1, "");
                let delimiter = w.getOr(i + 2, "");
                literal(sep, delimiter, !lex && delimiter == "\",\"");
                i += 3;
            }
            let target = resolveSort(scope, m, name);
            if (target.error != "") { return target.error; }
            let inner = "#layout." + beforeDot(target.name);
            if (embedded) { part.push(reference(inner)); i += 3; }
            part.push(reference(target.name));
            if (embedded) { part.push(reference(inner)); }
        }
        let op = w.getOr(i + 1, "");
        if (i + 1 < end && (op == "+" || op == "*" || op == "?")) {
            rhs.push(repetition(t, loc, layout, part, sep, op, punct));
            i++;
        } else { appendSymbols(rhs, part); }
    }
    let expected = "";
    if (recover && end == line.first + 2) { expected = sort; }
    let rule = SdfRule(sort, ctor, loc, rhs, lex, group, assoc, bracket, expected);
    if (recover) { t.repairs.push(rule); }
    else { t.rules.push(rule); }
    return "";
}

func sdfRuleAt(rules: SdfRules, i: Int) -> SdfRule {
    if (i < 0 || i >= rules.size()) {
        return SdfRule("", "", SdfOrigin("", 0, 0), makeSdfSymbols(), false, "", "", false, "");
    }
    return rules.handle.items.state.slots[i];
}

@private func requiredSymbols(rhs: SdfSymbols, nullable: SdfNames) -> Int {
    let required = 0;
    for (let i = 0; i < rhs.size(); i++) {
        let sym = rhs.getOr(i, reference(""));
        if (!nullable.contains(sym.sort)) { required++; }
    }
    return required;
}

specialize UnitEdges = std.Map(String, SdfNames);

@private func visitUnit(sort: String, units: UnitEdges, active: SdfNames, done: SdfNames) -> String {
    if (done.contains(sort)) { return ""; }
    if (!active.add(sort)) { return "zero-width recursion through " + sort; }
    let targets = units.getOr(sort, makeSdfNames());
    for (let i = 0; i < targets.size(); i++) {
        let error = visitUnit(targets.getOr(i, ""), units, active, done);
        if (error != "") { return error; }
    }
    active.erase(sort);
    done.add(sort);
    return "";
}

// A unit edge can be traversed without consuming any surrounding bytes.
// A cycle therefore produces infinitely many trees for the same span.
func validateRules(rules: SdfRules) -> String {
    let names = makeSdfNames();
    let nullable = makeSdfNames();
    let previous = -1;
    while (previous != nullable.size()) {
        previous = nullable.size();
        for (let i = 0; i < rules.size(); i++) {
            let r = sdfRuleAt(rules, i);
            names.add(r.sort);
            if (requiredSymbols(r.rhs, nullable) == 0) { nullable.add(r.sort); }
        }
    }
    let units = makeUnitEdges();
    for (let i = 0; i < rules.size(); i++) {
        let r = sdfRuleAt(rules, i);
        let required = requiredSymbols(r.rhs, nullable);
        for (let j = 0; j < r.rhs.size(); j++) {
            let sym = r.rhs.getOr(j, reference(""));
            if (sym.sort == "") { continue; }
            if (!names.contains(sym.sort)) { return "undefined sort " + sym.sort + " in " + r.loc.moduleName; }
            if (required == 0 || (required == 1 && !nullable.contains(sym.sort))) {
                let targets = units.getOr(r.sort, makeSdfNames());
                targets.add(sym.sort);
                if (!units.contains(r.sort)) { units.put(r.sort, targets); }
            }
        }
    }
    let active = makeSdfNames();
    let done = makeSdfNames();
    for (let i = 0; i < names.size(); i++) {
        let error = visitUnit(names.getOr(i, ""), units, active, done);
        if (error != "") { return error; }
    }
    return "";
}
