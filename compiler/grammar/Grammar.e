import compiler.grammar.Operators;
import compiler.parser.Recovery;
import compiler.grammar.Priority;
import compiler.grammar.Link;
import compiler.grammar.Reader;
import compiler.grammar.Validate;
import compiler.source;
import std.fs;
import compiler.parser.Sglr;
import std.strings;
import std.bitset;

specialize SortNames = std.Vector(String);
specialize Constructors = std.Map(Int, String);
specialize EliteRules = std.Set(Int);
struct Grammar {
    let names: SortNames;
    let rules: Rules;
    let constructors: Constructors;
    let operators: BoundOperators;
    let eliteRules: EliteRules;
    let absent: EliteRules;
    let lexical: SdfNames;
    let guards: ParseGuards;
    let priority: Priorities;
    let recovering: Bool;
    let repairs: RepairRules;
}

@private func sortId(g: Grammar, name: String) -> Int {
    for (let i = 0; i < g.names.size(); i++) {
        if (name != "" && g.names.getOr(i, "") == name) { return 256 + i; }
    }
    g.names.push(name);
    return 255 + g.names.size();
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

@private func terminal(g: Grammar, token: String) -> Int {
    let text = view(token);
    let range = text.byteAt(0) == 91;
    let sym = -1;
    if (range) { sym = sortId(g, ""); }
    let seen = bitSet(256);
    let i = 1;
    while (i < text.size() - 1) {
        let first = decodeByte(text, i);
        i = first.next;
        if (!range) { sym = pair(g, sym, first.value); continue; }
        let high = first.value;
        if (i + 2 < text.size() && text.byteAt(i) == 45) {
            let last = decodeByte(text, i + 1);
            high = last.value;
            i = last.next;
        }
        for (let k = first.value; k <= high; k++) {
            if (seen.add(k)) { g.rules.push(Rule(sym, k, -1)); }
        }
    }
    if (sym < 0) { sym = sortId(g, ""); g.rules.push(Rule(sym, -1, -1)); }
    return sym;
}

// Only punctuation marked insertable by Stage 0 may be synthesized.
@private func punctuation(g: Grammar, sym: Int) -> Int {
    if (!g.recovering || sym < 0 || sym >= 256) { return sym; }
    let allowed = view(",;:)]}");
    for (let i = 0; i < allowed.size(); i++) {
        if (allowed.byteAt(i) == sym) {
            let id = sortId(g, "");
            g.rules.push(Rule(id, sym, -1));
            g.repairs.put(g.rules.size(), allowed.subview(i, i + 1).toString());
            g.rules.push(Rule(id, -1, -1));
            return id;
        }
    }
    return sym;
}

@private func lowerLine(g: Grammar, m: SdfModule, scope: SdfNames, line: SdfLine, groups: SdfNames, bindings: OperatorBindings) -> String {
    let words = m.words;
    let head = words.getOr(line.first, "");
    if (line.section == "priorities") { return addPriority(g.priority, words, line, scope); }
    if (line.section == "restrictions") {
        let target = resolveSort(scope, head);
        if (target == "") { return "unknown or ambiguous sort " + head; }
        let id = sortId(g, target);
        let bits = g.guards.follow.getOr(id, bitSet(256));
        let text = view(words.getOr(line.first + 2, ""));
        let pos = 1;
        while (pos < text.size() - 1) {
            let first = decodeByte(text, pos);
            pos = first.next;
            let high = first.value;
            if (pos + 2 < text.size() && text.byteAt(pos) == 45) {
                let last = decodeByte(text, pos + 1);
                pos = last.next;
                high = last.value;
            }
            for (let k = first.value; k <= high; k++) { bits.add(k); }
        }
        g.guards.follow.put(id, bits);
        return "";
    }
    let name = head;
    let ctor = "";
    if (line.section == "syntax") {
        name = sortOwner(head);
        if (name != head) { ctor = view(head).subview(len(name) + 1, len(head)).toString(); }
    } else if (line.section != "lex") { return "unsupported section " + line.section; }
    let lhs = resolveSort(scope, name);
    if (name == "LAYOUT") { lhs = m.name + ".#space"; }
    if (lhs == "") { return "unknown or ambiguous sort " + name; }
    let layout = -1;
    if (line.section == "syntax") { layout = sortId(g, sortOwner(lhs) + ".#layout"); }
    else { g.lexical.add(lhs); }
    if (line.limit - line.first == 6 && words.getOr(line.first + 4, "") == "reject"
        && words.getOr(line.first + 3, "") == "{") {
        let literal = view(words.getOr(line.first + 2, ""));
        let spelling = stringBuilder();
        let pos = 1;
        while (pos < literal.size() - 1) {
            let part = decodeByte(literal, pos);
            if (!spelling.appendByte(part.value)) { return "invalid rejected literal"; }
            pos = part.next;
        }
        g.guards.rejected.add(toString(sortId(g, lhs)) + ":" + spelling.toString());
        return "";
    }
    let limit = line.limit;
    let group = "";
    if (ctor != "") { group = lhs + "." + ctor; }
    let assoc = "";
    let bracket = false;
    let repair = false;
    if (words.getOr(limit - 1, "") == "}") {
        limit -= 2;
        while (words.getOr(limit, "") != "{") { limit--; }
        for (let j = limit + 1; j < line.limit - 1; j++) {
            let attr = words.getOr(j, "");
            if (attr == "group") { j++; group = words.getOr(j, ""); }
            else if (attr == "bracket") { bracket = true; }
            else if (attr == "recover") { repair = true; }
            else if (attr != ",") { assoc = attr; }
        }
    }
    if (repair && !g.recovering) { return ""; }
    let openLeft = false;
    let openRight = false;
    let rhs = -1;
    let conflict = -1;
    let afterEmbed = false;
    let i = line.first + 2;
    while (i < limit) {
        let first = i == line.first + 2;
        let token = words.getOr(i, "");
        let separator = -1;
        if (token == "{") {
            if (i + 4 >= limit || words.getOr(i + 3, "") != "}") { return "unsupported attribute"; }
            separator = terminal(g, words.getOr(i + 2, ""));
            if (layout >= 0 && separator == 44) { separator = punctuation(g, separator); }
            token = words.getOr(i + 1, "");
            i += 3;
        }
        let sym = -1;
        let embedded = token == "embed" && i + 3 < limit && words.getOr(i + 1, "") == "("
            && words.getOr(i + 3, "") == ")";
        if (embedded) {
            let target = resolveSort(scope, words.getOr(i + 2, ""));
            if (target == "") { return "unknown or ambiguous embedded sort"; }
            let inner = sortId(g, sortOwner(target) + ".#layout");
            sym = pair(g, pair(g, inner, sortId(g, target)), inner);
            i += 3;
        } else if (startsWith(token, "[") || view(token).byteAt(0) == 34) {
            sym = terminal(g, token);
            if (layout >= 0) { sym = punctuation(g, sym); }
        } else {
            let resolved = resolveSort(scope, token);
            if (resolved == "") { return "unknown or ambiguous sort " + token; }
            sym = sortId(g, resolved);
        }
        i++;
        if (i < limit) {
            let op = words.getOr(i, "");
            if (op == "+" || op == "*" || op == "?") {
                // An absent optional sort still occupies its AST slot.
                if (op == "?" && layout >= 0 && view(token).byteAt(0) != 34) {
                    g.absent.add(g.rules.size());
                }
                sym = repeatSymbol(g, sym, view(op).byteAt(0), layout, separator);
                i++;
            }
        }
        if (!bracket && layout >= 0 && sym == sortId(g, lhs) && (first || i == limit)) {
            if (first) { openLeft = true; }
            if (i == limit) { openRight = true; }
            if (group != "") {
                let equal = assoc == "non-assoc" || (first && assoc == "right") || (!first && assoc == "left");
                sym = operandSort(g, sym, group, first, equal);
            }
        }
        // Stage 0 reports a non-associative chain after reading its right
        // operand. A diagnostic path ends in a sort without productions,
        // so it cannot contribute any successful derivation.
        if (layout >= 0 && rhs >= 0 && !afterEmbed && !embedded) {
            rhs = pair(g, rhs, layout);
            if (conflict >= 0) { conflict = pair(g, conflict, layout); }
        }
        if (first && openLeft && assoc == "non-assoc" && group != "") {
            conflict = operandSort(g, sortId(g, lhs), group, true, false);
        } else if (conflict >= 0) { conflict = pair(g, conflict, sym); }
        rhs = pair(g, rhs, sym);
        afterEmbed = embedded;
    }
    if (conflict >= 0 && openRight) {
        g.rules.push(Rule(sortId(g, lhs), conflict, sortId(g, "")));
    }
    if (ctor != "") {
        let key = lhs + "." + ctor;
        if (!groups.add(key)) { return "duplicate constructor " + key; }
        g.constructors.put(g.rules.size(), ctor);
        let binding = m.name + ":" + ctor;
        if (lhs == "Elite.Expr" && bindings.contains(binding)) {
            g.operators.put(g.rules.size(), bindings.getOr(binding, OperatorBinding("", "")));
        }
        if (startsWith(lhs, "Elite.")) { g.eliteRules.add(g.rules.size()); }
    }
    if (repair) {
        let expected = "";
        if (rhs < 0) { expected = lhs; }
        g.repairs.put(g.rules.size(), expected);
    } else if (layout >= 0) { g.priority.bindings.push(Binding(g.rules.size(), group, openLeft, openRight)); }
    g.rules.push(Rule(sortId(g, lhs), rhs, -1));
    return "";
}

// Restrict direct recursive operands by specializing their sort. Reuse
// the original binary RHS so filtering one parent cannot mutate its peers.
@private func operandSort(g: Grammar, sort: Int, group: String, left: Bool, equal: Bool) -> Int {
    let slots = g.priority.operands;
    for (let i = 0; i < slots.size(); i++) {
        let slot = slots.getOr(i, Operand(0, 0, "", false, false));
        if (slot.sort == sort && slot.group == group && slot.left == left
            && slot.excludeEqual == equal) { return slot.symbol; }
    }
    let id = sortId(g, "");
    slots.push(Operand(id, sort, group, left, equal));
    return id;
}

@private func specializeOperands(g: Grammar) -> Void {
    let p = g.priority;
    for (let i = 0; i < p.operands.size(); i++) {
        let slot = p.operands.getOr(i, Operand(0, 0, "", false, false));
        let lower = p.lower.getOr(slot.group, makeSdfNames());
        for (let j = 0; j < p.bindings.size(); j++) {
            let child = p.bindings.getOr(j, Binding(0, "", false, false));
            let rule = ruleAt(g.rules, child.rule);
            if (rule.lhs != slot.sort) { continue; }
            let exposed = (slot.left && child.right) || (!slot.left && child.left)
                || (!child.left && !child.right);
            if (exposed && (lower.contains(child.group)
                || (slot.excludeEqual && child.group == slot.group))) { continue; }
            if (g.constructors.contains(child.rule)) {
                g.constructors.put(g.rules.size(), g.constructors.getOr(child.rule, ""));
                if (g.operators.contains(child.rule)) {
                    g.operators.put(g.rules.size(), g.operators.getOr(child.rule, OperatorBinding("", "")));
                }
                if (g.eliteRules.contains(child.rule)) { g.eliteRules.add(g.rules.size()); }
            }
            g.rules.push(Rule(slot.symbol, rule.first, rule.second));
        }
    }
}

func newGrammar(recovering: Bool = false) -> Grammar {
    return Grammar(makeSortNames(), makeRules(), makeConstructors(), makeBoundOperators(), makeEliteRules(), makeEliteRules(), makeSdfNames(), parseGuards(), priorities(), recovering, makeRepairRules());
}

func linkGrammar(g: Grammar, file: SourceFile) -> String {
    let graph = sdfGraph();
    let m = readSdf(file);
    let error = loadSdfGraph(graph, file, m, parentPath(absolutePath(file.path).path));
    if (error != "") { return error; }
    if (m.starts.size() != 1) { return "specify a single start symbol"; }
    let entry = resolveSort(graph.scopes.getOr(m.name, makeSdfNames()), m.starts.getOr(0, ""));
    if (entry == "") { return "unknown or ambiguous start symbol"; }
    sortId(g, "");
    g.rules.push(Rule(256, -1, -1));
    let groups = makeSdfNames();
    for (let i = 0; i < graph.modules.size(); i++) {
        let part = graph.modules.getOr(i, m);
        let scope = graph.scopes.getOr(part.name, makeSdfNames());
        let space = sortId(g, part.name + ".#layout");
        g.rules.push(Rule(space, -1, -1));
        for (let j = 0; j < part.lines.size(); j++) {
            let line = part.lines.getOr(j, SdfLine("", 0, 0, 0, 0));
            let problem = lowerLine(g, part, scope, line, groups, graph.operators);
            if (problem != "") { return problem; }
        }
        if (g.recovering) {
            // Deletions consume exactly one byte at a layout boundary.
            let water = sortId(g, "");
            for (let b = 0; b < 256; b++) {
                g.repairs.put(g.rules.size(), "");
                g.rules.push(Rule(water, b, -1));
            }
            g.rules.push(Rule(space, space, water));
        }
        if (g.lexical.contains(part.name + ".#space")) {
            g.rules.push(Rule(space, space, sortId(g, part.name + ".#space")));
        }
    }
    let problem = closePriorities(g.priority, groups);
    if (problem != "") { return problem; }
    specializeOperands(g);
    let layout = sortId(g, sortOwner(entry) + ".#layout");
    let root = pair(g, pair(g, layout, sortId(g, entry)), layout);
    g.rules.set(0, Rule(256, root, -1));
    return "";
}

func readGrammar(text: String) -> Rules {
    let g = newGrammar();
    let file = indexSource("input.sdf3", text);
    let m = readSdf(file);
    if (m.imports.size() != 0 || linkGrammar(g, file) != ""
        || g.guards.follow.size() != 0 || g.guards.rejected.size() != 0) { return makeRules(); }
    return g.rules;
}
