import compiler.ast.Tree;
import compiler.sema.Types;
import std.strings;

// Evaluate and validate the full predicate tree, including branches that
// would short-circuit. Canonical conjunctions also identify overloads.
specialize Predicates = std.Set(String);
struct Predicate { let key: String; let matches: Bool; let error: String; }

@private func invalidPredicate(message: String) -> Predicate {
    return Predicate("", false, message);
}

@private func predicate(t: AstTree, id: Int, actual: String, enclosing: Predicates) -> Predicate {
    let node = astNode(t, id);
    let label = astGet(t, id, "name");
    let op = label.text;
    if (node.kind == "NamedType") {
        if (op == "Type") { return Predicate("", true, ""); }
        if (op != "Integer" && op != "Numeric" && op != "Floating" && op != "Signed" && op != "Unsigned") {
            return invalidPredicate("Unsupported type predicate: " + op);
        }
        return Predicate(op, satisfies(op, actual), "");
    }
    let outer = op == "Type";
    if (outer) { op = "AllOf"; }
    if (op != "AllOf" && op != "AnyOf" && op != "Not") {
        return invalidPredicate("Unsupported type predicate: " + op);
    }
    if (op == "Not" && node.count != 2) { return invalidPredicate("Not expects exactly one constraint"); }
    if (node.count < 2) { return invalidPredicate(op + " expects at least one constraint"); }
    let keys = enclosing;
    let matches = op == "AllOf";
    for (let i = 1; i < node.count; i++) {
        let value = astAt(t, id, i);
        let child = astGet(t, value.child, "name");
        let flatten = op == "AllOf" && child.text == "AllOf";
        let nested = makePredicates();
        if (flatten) { nested = keys; }
        let part = predicate(t, value.child, actual, nested);
        if (part.error != "") { return part; }
        if (part.key == "") { return invalidPredicate("Invalid type predicate"); }
        if (!flatten && !keys.add(part.key)) { return invalidPredicate("Duplicate generic constraint"); }
        if (op == "AllOf") { matches = matches && part.matches; }
        else if (op == "AnyOf") { matches = matches || part.matches; }
        else { matches = !part.matches; }
    }
    let key = op + "(";
    for (let i = 0; i < keys.size(); i++) { key = key + keys.getOr(i, "") + ","; }
    return Predicate(key + ")", matches, "");
}

func checkPredicate(t: AstTree, param: Int, actual: String) -> Predicate {
    let annotation = astGet(t, param, "type");
    return predicate(t, annotation.child, actual, makePredicates());
}
