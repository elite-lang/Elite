import compiler.parser.grammar.Reader;
import compiler.parser.grammar.Validate;
import compiler.parser.grammar.Link;
import compiler.parser.grammar.Lower;
import std.bitset;
import std.strings;

specialize PriorityEdges = std.Map(String, String);
struct Priorities { let groups: SdfNames; let edges: PriorityEdges; }

@private func constraints(scope: SdfScope, t: SdfTable, p: Priorities, m: SdfModule, line: SdfLine, loc: String) -> String {
    let w = m.words;
    if (line.section == "restrictions") {
        let target = resolveSort(scope, m, w.getOr(line.first, ""));
        if (target.error != "") { return target.error; }
        let bits = characterSet(w.getOr(line.first + 2, ""));
        for (let i = 0; i < 256; i++) {
            if (bits.contains(i)) { t.forbidden.add(target.name + " " + toString(i)); }
        }
        return "";
    }
    let previous = "";
    for (let i = line.first; i < line.limit; i += 2) {
        let current = w.getOr(i, "");
        if (current == "{") {
            let name = w.getOr(i + 1, "");
            let target = resolveSort(scope, m, beforeDot(name));
            if (target.error != "") { return target.error; }
            current = target.name + "." + afterDotName(name);
            if (!t.constructors.contains(current)) { return "unknown constructor " + current; }
            i += 2;
        }
        p.groups.add(current);
        if (previous != "") {
            p.edges.put(previous + " " + current, loc);
        }
        previous = current;
    }
    return "";
}

// Visit in name order to report the same cycle and closing edge as Stage 0.
@private func visitGroup(p: Priorities, group: String, path: SdfWords, done: SdfNames, tighter: SdfNames) -> String {
    if (done.contains(group)) { return ""; }
    path.push(group);
    for (let i = 0; i < p.groups.size(); i++) {
        let next = p.groups.getOr(i, "");
        let key = group + " " + next;
        let loc = p.edges.getOr(key, "");
        if (loc == "") { continue; }
        for (let j = 0; j < path.size(); j++) {
            if (path.getOr(j, "") != next) { continue; }
            let message = loc + ": priority cycle: ";
            for (let k = j; k < path.size(); k++) {
                let a = path.getOr(k, "");
                let b = path.getOr(k + 1, next);
                message = message + a + " (" + p.edges.getOr(a + " " + b, "") + ") > ";
            }
            return message + next;
        }
        let error = visitGroup(p, next, path, done, tighter);
        if (error != "") { return error; }
        tighter.add(key);
        for (let j = 0; j < p.groups.size(); j++) {
            let lower = p.groups.getOr(j, "");
            if (tighter.contains(next + " " + lower)) { tighter.add(group + " " + lower); }
        }
    }
    path.removeAt(path.size() - 1);
    done.add(group);
    return "";
}

@private func compileModule(scope: SdfScope, t: SdfTable, p: Priorities, m: SdfModule, productions: Bool) -> String {
    let layout = "#layout." + m.name;
    let header = SdfOrigin(m.name, m.header, m.headerEnd);
    if (productions) { auxiliary(t, layout, header, makeSdfSymbols()); }
    let space = false;
    for (let i = 0; i < m.lines.size(); i++) {
        let line = m.lines.getOr(i, SdfLine("", 0, 0, 0, 0));
        if (productions != (line.section == "lex" || line.section == "syntax")) { continue; }
        let loc = origin(m, line.start);
        let error = checkLine(m.words, line);
        if (error == "") {
            if (productions) {
                if (line.section == "lex" && m.words.getOr(line.first, "") == "LAYOUT") { space = true; }
                error = lowerProduction(scope, t, m, line, SdfOrigin(m.name, line.start, line.end));
            } else { error = constraints(scope, t, p, m, line, loc); }
        }
        if (hexError(error)) { return error; }
        if (error != "") { return loc + ": " + error; }
    }
    if (space) {
        let rhs = makeSdfSymbols();
        rhs.push(reference(layout));
        rhs.push(reference("#space." + m.name));
        auxiliary(t, layout, header, rhs);
    }
    return "";
}

// Supply a fresh output table. Only consume it after a successful link.
func compileSdf(scope: SdfScope, root: SdfModule, start: String, t: SdfTable) -> String {
    let error = visitSdf(scope, root);
    if (error != "") { return error; }
    let entry = start;
    let loc = SdfOrigin(root.name, root.header, root.headerEnd);
    if (entry == "") {
        if (root.starts.size() != 1) { return origin(root, loc.start) + ": specify a single start symbol"; }
        entry = root.starts.getOr(0, "");
        loc = SdfOrigin(root.name, root.startAt, root.startEnd);
    }
    let target = resolveSort(scope, root, entry);
    if (target.error != "") { return origin(root, loc.start) + ": " + target.error; }
    let layout = reference("#layout." + beforeDot(target.name));
    let accept = makeSdfSymbols();
    accept.push(reference("#root"));
    auxiliary(t, "#accept", loc, accept);
    let rhs = makeSdfSymbols();
    rhs.push(layout);
    rhs.push(reference(target.name));
    rhs.push(layout);
    auxiliary(t, "#root", loc, rhs);
    let p = Priorities(makeSdfNames(), makePriorityEdges());
    for (let pass = 0; pass < 2; pass++) {
        for (let i = 0; i < scope.modules.size(); i++) {
            let name = scope.modules.keyOr(i, "");
            if (!scope.visible.contains(root.name + ":" + name)) { continue; }
            error = compileModule(scope, t, p, scope.modules.getOr(name, root), pass == 0);
            if (error != "") { return error; }
        }
    }
    let done = makeSdfNames();
    let path = makeSdfWords();
    for (let i = 0; i < p.groups.size(); i++) {
        error = visitGroup(p, p.groups.getOr(i, ""), path, done, t.tighter);
        if (error != "") { return error; }
    }
    return validateRules(t.rules);
}
