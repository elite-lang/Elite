import compiler.grammar.Reader;
import compiler.grammar.Link;
import std.strings;

// Track the two open ends separately. In a^-b the prefix minus does
// not compete with power at the left edge of the right operand.
struct Binding {
    let rule: Int;
    let group: String;
    let left: Bool;
    let right: Bool;
}
specialize Bindings = std.Vector(Binding);
struct Operand {
    let symbol: Int;
    let sort: Int;
    let group: String;
    let left: Bool;
    let excludeEqual: Bool;
}
specialize Operands = std.Vector(Operand);
struct Priorities {
    let lower: SdfScopes;
    let bindings: Bindings;
    let operands: Operands;
    let required: SdfNames;
}

func priorities() -> Priorities {
    return Priorities(makeSdfScopes(), makeBindings(), makeOperands(), makeSdfNames());
}

func addPriority(p: Priorities, words: SdfWords, line: SdfLine, scope: SdfNames) -> String {
    let previous = "";
    let i = line.first;
    while (i < line.limit) {
        let group = words.getOr(i, "");
        if (group == "{") {
            let label = words.getOr(i + 1, "");
            let sort = sortOwner(label);
            let target = resolveSort(scope, sort);
            if (target == "") { return "unknown or ambiguous sort " + sort; }
            group = target + view(label).subview(len(sort), len(label)).toString();
            p.required.add(group);
            i += 2;
        }
        if (previous != "") {
            let edges = p.lower.getOr(previous, makeSdfNames());
            edges.add(group);
            p.lower.put(previous, edges);
        }
        previous = group;
        i += 2;
    }
    return "";
}

func closePriorities(p: Priorities, groups: SdfNames) -> String {
    for (let i = 0; i < p.required.size(); i++) {
        let key = p.required.getOr(i, "");
        if (!groups.contains(key)) { return "unknown constructor " + key; }
    }
    for (let k = 0; k < p.lower.size(); k++) {
        let via = p.lower.keyOr(k, "");
        let targets = p.lower.getOr(via, makeSdfNames());
        for (let i = 0; i < p.lower.size(); i++) {
            let key = p.lower.keyOr(i, "");
            let edges = p.lower.getOr(key, makeSdfNames());
            if (!edges.contains(via)) { continue; }
            if (key == via || targets.contains(key)) { return "priority cycle through " + key; }
            for (let j = 0; j < targets.size(); j++) { edges.add(targets.getOr(j, "")); }
        }
    }
    return "";
}
