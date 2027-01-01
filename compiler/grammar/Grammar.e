import std.fs;
import compiler.grammar.Reader;
import compiler.grammar.Validate;
import compiler.source;
import compiler.parser.Sglr;
import std.strings;
import std.bitset;

struct Production {
    let lhs: Int; let symbol: Int; let first: Int; let limit: Int;
    let group: String; let assoc: String; let layout: Int;
    let left: Bool; let right: Bool;
}
specialize Productions = std.Vector(Production);
struct Priority { let high: String; let low: String; }
specialize Priorities = std.Vector(Priority);
struct Grammar {
    let names: SymbolNames; let rules: Rules; let filters: LexicalFilters;
    let entries: Productions; let priorities: Priorities; let words: SdfWords;
}

@private func sortId(g: Grammar, name: String) -> Int {
    for (let i = 0; name != "" && i < g.names.size(); i++) {
        if (g.names.getOr(i, "") == name) { return 256 + i; }
    }
    g.names.push(name);
    return 255 + g.names.size();
}

@private func letter(c: Int) -> Bool {
    return c == 95 || (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
}

@private func nameEnd(s: StringView, start: Int) -> Int {
    if (!letter(s.byteAt(start))) { return start; }
    let i = start + 1;
    while (letter(s.byteAt(i)) || (s.byteAt(i) >= 48 && s.byteAt(i) <= 57)) { i++; }
    return i;
}

@private func pair(g: Grammar, a: Int, b: Int) -> Int {
    if (a < 0) { return b; }
    let id = sortId(g, "");
    g.rules.push(Rule(id, a, b));
    return id;
}

@private func repeatSymbol(g: Grammar, sym: Int, op: Int, layout: Int, separator: Int) -> Int {
    let id = sortId(g, "");
    if (op != 43) { g.rules.push(Rule(id, -1, -1)); }
    if (op == 63) {
        g.rules.push(Rule(id, sym, -1));
        return id;
    }
    // Keep epsilon outside the list so a separator cannot appear first.
    let list = id;
    if (op == 42) {
        list = sortId(g, "");
        g.rules.push(Rule(id, list, -1));
    }
    g.rules.push(Rule(list, sym, -1));
    let prefix = list;
    if (layout >= 0) { prefix = pair(g, list, layout); }
    if (separator >= 0) {
        prefix = pair(g, prefix, separator);
        if (layout >= 0) { prefix = pair(g, prefix, layout); }
    }
    g.rules.push(Rule(list, prefix, sym));
    return id;
}

@private func byteClass(token: String) -> BitSet {
    let bytes = bitSet(256);
    let s = view(token);
    let pos = 1;
    while (pos < s.size() - 1) {
        let low = decodeByte(s, pos);
        pos = low.next;
        let high = low.value;
        if (pos + 2 < s.size() && s.byteAt(pos) == 45) {
            let last = decodeByte(s, pos + 1);
            high = last.value;
            pos = last.next;
        }
        for (let c = low.value; c <= high; c++) { bytes.add(c); }
    }
    return bytes;
}

@private func literal(token: String) -> String {
    let out = stringBuilder();
    let s = view(token);
    let pos = 1;
    while (pos < s.size() - 1) {
        let b = decodeByte(s, pos);
        if (!out.appendByte(b.value)) { return ""; }
        pos = b.next;
    }
    return out.toString();
}

@private func terminal(g: Grammar, token: String) -> Int {
    if (startsWith(token, "[")) {
        let set = byteClass(token);
        let sym = sortId(g, "");
        for (let i = 0; i < 256; i++) {
            if (set.contains(i)) { g.rules.push(Rule(sym, i, -1)); }
        }
        return sym;
    }
    if (startsWith(token, "\"")) {
        let s = view(token);
        let pos = 1;
        let sym = -1;
        while (pos < s.size() - 1) {
            let b = decodeByte(s, pos);
            sym = pair(g, sym, b.value);
            pos = b.next;
        }
        if (sym < 0) { sym = sortId(g, ""); g.rules.push(Rule(sym, -1, -1)); }
        return sym;
    }
    if (token == "" || nameEnd(view(token), 0) != len(token)) { return -1; }
    return sortId(g, token);
}

@private func tighter(g: Grammar, high: String, low: String) -> Bool {
    for (let i = 0; i < g.priorities.size(); i++) {
        let edge = g.priorities.getOr(i, Priority("", ""));
        if (edge.high == high && edge.low == low) { return true; }
    }
    return false;
}

@private func priorities(g: Grammar) -> Bool {
    for (let i = 0; i < g.priorities.size(); i++) {
        let a = g.priorities.getOr(i, Priority("", ""));
        if (a.high == a.low) { return false; }
        for (let j = 0; j < i; j++) {
            let b = g.priorities.getOr(j, Priority("", ""));
            if (a.low == b.high && !tighter(g, a.high, b.low)) {
                g.priorities.push(Priority(a.high, b.low));
            }
            if (b.low == a.high && !tighter(g, b.high, a.low)) {
                g.priorities.push(Priority(b.high, a.low));
            }
        }
    }
    return true;
}

@private func registerLine(g: Grammar, line: SdfLine, spacing: Int) -> Bool {
    let layout = spacing;
    let words = g.words;
    let key = words.getOr(line.first, "");
    let end = line.limit;
    if (line.section == "priorities") {
        let previous = "";
        for (let i = line.first; i < end; i += 2) {
            let current = words.getOr(i, "");
            if (current == "{") { current = words.getOr(i + 1, ""); i += 2; }
            if (previous != "") { g.priorities.push(Priority(previous, current)); }
            previous = current;
        }
        return true;
    }
    if (line.section == "restrictions") {
        let bytes = byteClass(words.getOr(line.first + 2, ""));
        return g.filters.push(LexicalFilter(sortId(g, key), bytes, ""));
    }
    let name = key;
    let dot = find(view(key), ".");
    let group = "";
    if (dot >= 0) {
        name = key[0:dot];
        group = key;
    }
    let lhs = sortId(g, name);
    let first = line.first + 2;
    let assoc = "";
    let bracket = false;
    if (words.getOr(end - 1, "") == "}") {
        end--;
        while (end > first && words.getOr(end, "") != "{") { end--; }
        for (let j = end + 1; j < line.limit - 1; j++) {
            let attr = words.getOr(j, "");
            if (attr == "reject") {
                let token = words.getOr(first, "");
                let value = literal(token);
                if (value == "" && len(token) > 2) { return false; }
                return g.filters.push(LexicalFilter(lhs, bitSet(0), value));
            }
            if (attr == "recover") { return true; }
            if (attr == "bracket") { bracket = true; }
            if (attr == "group") { j++; group = words.getOr(j, ""); }
            if (attr == "left" || attr == "right" || attr == "non-assoc") { assoc = attr; }
        }
    }
    if (line.section == "lex") { layout = -1; }
    let recursive = !bracket && layout >= 0 && first < end;
    let left = recursive && words.getOr(first, "") == name;
    let right = recursive && words.getOr(end - 1, "") == name;
    let symbol = lhs;
    if (layout >= 0) {
        symbol = sortId(g, "");
        if (dot >= 0 && !bracket) { g.names.set(symbol - 256, key); }
        g.rules.push(Rule(lhs, symbol, -1));
    }
    return g.entries.push(Production(lhs, symbol, first, end, group, assoc, layout, left, right));
}

@private func entryAt(g: Grammar, i: Int) -> Production {
    return g.entries.getOr(i, Production(-1, -1, 0, 0, "", "", -1, false, false));
}

// Compile direct recursive operands into restricted alternatives. Parentheses
// and other closed operands stop the precedence constraint.
@private func operand(g: Grammar, p: Production, left: Bool, conflict: Bool) -> Int {
    if (p.group == "" && p.assoc == "") { return p.lhs; }
    let id = sortId(g, "");
    for (let j = 0; j < g.entries.size(); j++) {
        let q = entryAt(g, j);
        if (q.lhs != p.lhs) { continue; }
        let exposed = (!q.left && !q.right) || (left && q.right) || (!left && q.left);
        if (conflict) {
            if (exposed && p.group == q.group) { g.rules.push(Rule(id, q.symbol, -1)); }
            continue;
        }
        if (exposed && tighter(g, p.group, q.group)) { continue; }
        if (exposed && p.group == q.group && (p.assoc == "non-assoc" ||
            (left && p.assoc == "right") || (!left && p.assoc == "left"))) { continue; }
        g.rules.push(Rule(id, q.symbol, -1));
    }
    return id;
}

@private func production(g: Grammar, p: Production, conflict: Bool) -> Bool {
    let words = g.words;
    let rhs = -1;
    for (let i = p.first; i < p.limit; i++) {
        let token = words.getOr(i, "");
        let sym = -1;
        let separator = -1;
        if (token == "{") {
            sym = terminal(g, words.getOr(i + 1, ""));
            separator = terminal(g, words.getOr(i + 2, ""));
            i += 3;
        } else if (i == p.first && p.left) { sym = operand(g, p, true, conflict); }
        else if (i == p.limit - 1 && p.right) { sym = operand(g, p, false, false); }
        else { sym = terminal(g, token); }
        if (sym < 0) { return false; }
        if (i + 1 < p.limit) {
            let op = words.getOr(i + 1, "");
            if (op == "+" || op == "*" || op == "?") {
                sym = repeatSymbol(g, sym, view(op).byteAt(0), p.layout, separator);
                i++;
            }
        }
        // Keep empty optionals and lists as distinct constructor slots.
        if (p.layout >= 0 && g.names.getOr(p.symbol - 256, "") != "" &&
            !startsWith(token, "\"") && !startsWith(token, "[") &&
            !endsWith(token, "Keyword") && !endsWith(token, "Token")) {
            let slot = sortId(g, "");
            g.names.set(slot - 256, "$slot");
            g.rules.push(Rule(slot, sym, -1));
            sym = slot;
        }
        if (p.layout >= 0 && rhs >= 0) { rhs = pair(g, rhs, p.layout); }
        rhs = pair(g, rhs, sym);
    }
    // Stage 0 checks non-associativity at reduction time. Keep the
    // conflicting path alive through the final operand for error offsets,
    // but never allow it to produce a parent in the accepted forest.
    if (conflict) { return g.rules.push(Rule(p.symbol, rhs, -2)); }
    return g.rules.push(Rule(p.symbol, rhs, -1));
}

// Link sibling modules in dependency order. Keep the root start symbol
// and rebase each declaration onto the shared token pool exactly once.
@private func registerModule(g: Grammar, m: SdfModule, directory: String, layout: Int,
                             active: SdfNames, done: SdfNames) -> Bool {
    if (!active.add(m.name)) { return false; }
    for (let i = 0; i < m.imports.size(); i++) {
        let name = m.imports.getOr(i, "");
        if (done.contains(name)) { continue; }
        if (directory == "" || name == "" || nameEnd(view(name), 0) != len(name)) { return false; }
        let resolved = resolveWithin(directory, name + ".sdf3");
        if (!resolved.ok || !isFile(resolved.path)) { return false; }
        let file = loadSource(resolved.path);
        if (!file.ok) { return false; }
        let dep = readSdf(file);
        if (validateSdf(file, dep) != "" || dep.name != name ||
            !registerModule(g, dep, directory, layout, active, done)) { return false; }
    }
    let base = g.words.size();
    for (let i = 0; i < m.words.size(); i++) {
        if (!g.words.push(m.words.getOr(i, ""))) { return false; }
    }
    for (let i = 0; i < m.lines.size(); i++) {
        let line = m.lines.getOr(i, SdfLine("", 0, 0, 0, 0));
        let rebased = SdfLine(line.section, line.start, line.end, base + line.first, base + line.limit);
        if (!registerLine(g, rebased, layout)) { return false; }
    }
    active.erase(m.name);
    return done.add(m.name);
}

func readGrammar(text: String) -> ParseTable { return compileGrammar(indexSource("", text)); }

func compileGrammar(file: SourceFile) -> ParseTable {
    let bad = ParseTable(makeRules(), makeLexicalFilters(), makeSymbolNames(), -1);
    let m = readSdf(file);
    if (validateSdf(file, m) != "" || m.starts.size() != 1) { return bad; }
    let directory = "";
    if (file.path != "") { directory = parentPath(absolutePath(file.path).path); }
    let g = Grammar(makeSymbolNames(), makeRules(), makeLexicalFilters(), makeProductions(), makePriorities(), makeSdfWords());
    sortId(g, "");
    let space = sortId(g, "LAYOUT");
    let layout = sortId(g, "");
    g.rules.push(Rule(256, -1, -1));
    g.rules.push(Rule(layout, -1, -1));
    let root = sortId(g, m.starts.getOr(0, ""));
    if (!registerModule(g, m, directory, layout, makeSdfNames(), makeSdfNames())) { return bad; }
    if (!priorities(g)) { return bad; }
    for (let i = 0; i < g.entries.size(); i++) {
        let p = entryAt(g, i);
        if (!production(g, p, false)) { return bad; }
        if (p.left && p.right && p.assoc == "non-assoc" && !production(g, p, true)) { return bad; }
    }
    let defined = bitSet(g.names.size());
    for (let i = 0; i < g.rules.size(); i++) { defined.add(ruleAt(g.rules, i).lhs - 256); }
    for (let i = 1; i < g.names.size(); i++) {
        if (!defined.contains(i) && i + 256 != space) { return bad; }
    }
    if (defined.contains(space - 256)) {
        g.rules.push(Rule(layout, layout, space));
    } else {
        for (let j = 0; j < g.rules.size(); j++) {
            let r = ruleAt(g.rules, j);
            if (r.first == space || r.second == space || root == space) { return bad; }
        }
    }
    g.rules.set(0, Rule(256, pair(g, pair(g, layout, root), layout), -1));
    return ParseTable(g.rules, g.filters, g.names, layout);
}
