import compiler.parser.Sglr;
import std.strings;
import std.bitset;

specialize SortNames = std.Vector(String);
struct Grammar { let names: SortNames; let rules: Rules; }

@private func sortId(g: Grammar, name: String) -> Int {
    for (let i = 0; i < g.names.size(); i++) {
        if (name != "" && g.names.getOr(i, "") == name) { return 256 + i; }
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

@private func repeatSymbol(g: Grammar, sym: Int, op: Int, layout: Int) -> Int {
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
    g.rules.push(Rule(list, prefix, sym));
    return id;
}

@private func escaped(c: Int) -> Int {
    if (c == 110) { return 10; }
    if (c == 114) { return 13; }
    if (c == 116) { return 9; }
    if (letter(c)) { return -1; }
    return c;
}

@private func production(g: Grammar, s: StringView, layout: Int) -> Bool {
    let end = nameEnd(s, 0);
    if (end == 0) { return false; }
    let lhs = sortId(g, s.subview(0, end).toString());
    if (s.byteAt(end) == 46) {
        let ctor = nameEnd(s, end + 1);
        if (ctor == end + 1) { return false; }
        end = ctor;
    }
    let i = end;
    while (s.byteAt(i) == 32 || s.byteAt(i) == 9) { i++; }
    if (s.byteAt(i) != 61) { return false; }
    i++;
    let rhs = -1;
    while (i < s.size()) {
        let c = s.byteAt(i);
        if (c == 32 || c == 9) { i++; continue; }
        let sym = -1;
        if (c == 34 || c == 91) {
            let close = 34;
            if (c == 91) { close = 93; sym = sortId(g, ""); }
            i++;
            let start = i;
            let seen = bitSet(256);
            while (i < s.size() && s.byteAt(i) != close) {
                let b = s.byteAt(i);
                i++;
                if (b == 92) { b = escaped(s.byteAt(i)); i++; }
                if (b < 0) { return false; }
                if (close == 34) { sym = pair(g, sym, b); continue; }
                let high = b;
                if (s.byteAt(i) == 45 && s.byteAt(i + 1) != close) {
                    high = s.byteAt(i + 1);
                    if (high < b || high == 92) { return false; }
                    i += 2;
                }
                for (let k = b; k <= high; k++) {
                    if (seen.add(k)) { g.rules.push(Rule(sym, k, -1)); }
                }
            }
            if (i >= s.size() || (i == start && close == 93)) { return false; }
            i++;
            if (sym < 0) { sym = sortId(g, ""); g.rules.push(Rule(sym, -1, -1)); }
        } else {
            let stop = nameEnd(s, i);
            if (stop == i) { return false; }
            sym = sortId(g, s.subview(i, stop).toString());
            i = stop;
        }
        let op = s.byteAt(i);
        if (op == 43 || op == 42 || op == 63) {
            sym = repeatSymbol(g, sym, op, layout);
            i++;
        }
        if (layout >= 0 && rhs >= 0) { rhs = pair(g, rhs, layout); }
        rhs = pair(g, rhs, sym);
    }
    return g.rules.push(Rule(lhs, rhs, -1));
}

// Return an empty rule set on malformed or unsupported syntax.
func readGrammar(text: String) -> Rules {
    let bad = makeRules();
    let g = Grammar(makeSortNames(), makeRules());
    sortId(g, "");
    let space = sortId(g, "LAYOUT");
    let layout = sortId(g, "");
    g.rules.push(Rule(256, -1, -1));
    g.rules.push(Rule(layout, -1, -1));
    let root = -1;
    let mode = 0;
    let source = view(text);
    let pos = 0;
    while (pos < source.size()) {
        let end = source.find("\n", pos);
        if (end < 0) { end = source.size(); }
        let line = source.subview(pos, end).trim();
        pos = end + 1;
        if (line.size() == 0 || line.startsWith("//") || line.startsWith("module ")) { continue; }
        if (line.startsWith("context-free sorts ")) { continue; }
        if (line.startsWith("context-free start-symbols ")) {
            let name = line.subview(len("context-free start-symbols "), line.size()).trim();
            if (root >= 0 || name.size() == 0 || nameEnd(name, 0) != name.size()) { return bad; }
            root = sortId(g, name.toString());
            continue;
        }
        if (line.toString() == "lexical syntax") { mode = -1; continue; }
        if (line.toString() == "context-free syntax") { mode = layout; continue; }
        if (mode == 0 || !production(g, line, mode)) { return bad; }
    }
    if (root < 0) { return bad; }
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
    return g.rules;
}
