import library.inference;
import compiler.ast.Tree;
import compiler.typesystem.types.Types;
import std.strings;

// Validate every branch at declaration time. Evaluation may short-circuit.
// Canonical conjunctions also identify overloads.
specialize Predicates = std.Set(String);
struct Predicate { let key: String; let matches: Bool; let error: String; }

@private func invalidPredicate(message: String) -> Predicate {
    return Predicate("", false, message);
}

// Resolve exact field and operator types without checking a candidate body.
// A lookup with no receiver is used during declaration validation.
@private func structural(t: AstTree, id: Int, rule: String, actual: String, lookup: Fn(Int, String, String, String)) -> Predicate {
    let node = astNode(t, id);
    let first = astGet(t, id, "arguments");
    let kind = astNode(t, first.child);
    if (node.count < 2 || node.count > 3 || kind.kind != "NamedType") {
        return invalidPredicate("Expected " + rule + "(name[, type])");
    }
    let label = astGet(t, first.child, "name");
    let name = label.text;
    let expected = "";
    if (node.count == 3) {
        let second = astGet(t, id, "arguments", 1);
        let target = astNode(t, second.child);
        if (target.kind != "NamedType") { return invalidPredicate("Expected named result type"); }
        let ty = astGet(t, second.child, "name");
        expected = canonicalType(ty.text);
    }
    let key = rule + "(" + name + "," + expected + ")";
    if (rule == "Operator") {
        name = operatorToken(name);
        if (name == "") { return invalidPredicate("Unknown operator constraint: " + label.text); }
        if (expected == "") {
            expected = actual;
            if (operatorReturnsBool(name)) { expected = "Bool"; }
        }
    }
    if (actual == "") { return Predicate(key, false, ""); }
    let result = lookup(id, rule, name);
    return Predicate(key, result != "" && (expected == "" || result == expected), "");
}

@private func argumentKey(t: AstTree, id: Int) -> String {
    let node = astNode(t, id);
    let label = astGet(t, id, "name");
    let key = label.text + "(";
    for (let i = 1; i < node.count; i++) {
        let item = astAt(t, id, i);
        key = key + argumentKey(t, item.child) + ",";
    }
    return key + ")";
}

@private func guardKey(t: AstTree, id: Int) -> String {
    let node = astNode(t, id);
    let result = node.kind + "(";
    for (let i = 0; i < node.count; i++) {
        let v = astAt(t, id, i);
        if (v.child != 0) { result = result + guardKey(t, v.child); }
        else { result = result + toString(len(v.text)) + ":" + v.text + ":" + toString(Int(v.number)); }
        result = result + ",";
    }
    return result + ")";
}

@private func predicate(t: AstTree, id: Int, actual: String, enclosing: Predicates, lookup: Fn(Int, String, String, String)) -> Predicate {
    let node = astNode(t, id);
    let label = astGet(t, id, "name");
    let op = label.text;
    // A relation can mention more than one variable. Check it after binding.
    if (node.kind == "ValueArgument") { return Predicate(guardKey(t, id), true, ""); }
    if (view(op).find(".") >= 0) {
        return Predicate(argumentKey(t, id), actual != "" && lookup(id, "Predicate", op) == "true", "");
    }
    if (node.kind == "NamedType") {
        if (op == "Type") { return Predicate("", true, ""); }
        let target = canonicalType(op);
        if (scalarType(target)) { return Predicate(target, canonicalType(actual) == target, ""); }
        if (actual != "") {
            let exact = lookup(id, "Singleton", op);
            if (exact != "") { return Predicate(op, exact == "true", ""); }
        }
        // The default acceptType policy returns false for an unknown rule.
        return Predicate(op, satisfies(op, actual), "");
    }
    if (op == "Method" || op == "Implements") {
        let arg = astGet(t, id, "arguments");
        let name = astGet(t, arg.child, "name");
        let labelNode = astNode(t, arg.child);
        if (labelNode.kind != "NamedType" || name.text == "" || node.count < 2 || node.count > 3 || (op == "Implements" && node.count != 2)) {
            return invalidPredicate("Invalid " + op + " constraint");
        }
        let key = op + "(" + name.text;
        if (node.count == 3) {
            let sig = astGet(t, id, "arguments", 1);
            let family = astGet(t, sig.child, "name");
            let target = astNode(t, sig.child);
            if (family.text != "Fn" || target.kind != "ApplyType" || target.count < 2) {
                return invalidPredicate("Method requires a Fn signature");
            }
            key = key + "," + argumentKey(t, sig.child);
        }
        return Predicate(key + ")", actual != "" && lookup(id, op, name.text) == "true", "");
    }
    if (op == "Operator" || op == "Member") { return structural(t, id, op, actual, lookup); }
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
        if (actual != "" && ((op == "AllOf" && !matches) || (op == "AnyOf" && matches))) { break; }
        let value = astAt(t, id, i);
        let child = astGet(t, value.child, "name");
        if (outer && child.text == "Any") {
            let domain = astNode(t, value.child);
            if (domain.kind == "NamedType") { continue; }
        }
        let flatten = op == "AllOf" && child.text == "AllOf";
        let nested = makePredicates();
        if (flatten) { nested = keys; }
        let part = predicate(t, value.child, actual, nested, lookup);
        if (part.error != "") { return part; }
        if (part.key == "") { return invalidPredicate("Invalid type predicate"); }
        if (!flatten && !keys.add(part.key)) { return invalidPredicate("Duplicate generic constraint"); }
        if (op == "AllOf") { matches = matches && part.matches; }
        else if (op == "AnyOf") { matches = matches || part.matches; }
        else { matches = !part.matches; }
    }
    if (outer && keys.size() == 0) { return Predicate("", true, ""); }
    let key = op + "(";
    for (let i = 0; i < keys.size(); i++) { key = key + keys.getOr(i, "") + ","; }
    return Predicate(key + ")", matches, "");
}

func checkPredicate(t: AstTree, param: Int, actual: String) -> Predicate {
    return evaluatePredicate(t, param, actual, (id: Int, rule: String, name: String) => "");
}

func evaluatePredicate(t: AstTree, param: Int, actual: String, lookup: Fn(Int, String, String, String)) -> Predicate {
    let annotation = astGet(t, param, "type");
    return predicate(t, annotation.child, actual, makePredicates(), lookup);
}

func evaluateRule(t: AstTree, id: Int, actual: String, lookup: Fn(Int, String, String, String)) -> Predicate {
    return predicate(t, id, actual, makePredicates(), lookup);
}
