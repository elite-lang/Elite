import compiler.ast.Tree;
import compiler.sema.Model;
import compiler.sema.Types;
import std.strings;

@private func identifier(s: Scope, id: Int, read: Bool) -> String {
    let a = s.analysis;
    let name = textOf(a.tree, id, "name");
    let decl = localId(s, name, 0);
    if (decl == 0) {
        for (let i = 0; i < a.constants.size(); i++) {
            let constant = a.constants.getOr(i, 0);
            if (visibleDecl(s, constant) && declName(a.tree, constant) == name) {
                if (decl != 0) { return reject(s, id, "Ambiguous constant: " + name); }
                decl = constant;
            }
        }
        if (decl == 0) { return reject(s, id, "Unbound variable: " + name); }
        a.bindings.put(id, decl);
        let ty = a.types.getOr(decl, "");
        if (ty == "") { return reject(s, id, "Unresolved constant: " + name); }
        return ty;
    }
    a.bindings.put(id, decl);
    if (s.checking && read && !s.assigned.contains(decl)) {
        return reject(s, id, "possibly uninitialized variable: " + name);
    }
    return a.types.getOr(decl, "");
}

@private func fieldType(s: Scope, id: Int, owner: String, name: String) -> String {
    let a = s.analysis;
    let t = a.tree;
    let record = recordFor(s, owner);
    let body = childOf(t, record, "body");
    let node = astNode(t, body);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, body, i);
        if (declName(t, item.child) == name) {
            a.bindings.put(id, item.child);
            return annotation(t, item.child, "type");
        }
    }
    return reject(s, id, "Unknown field " + owner + "." + name);
}

struct Candidate { let score: Int; let result: String; let bound: String; }

// Bind explicit type parameters from the actual arguments before computing
// conversion costs. Every occurrence of a type parameter must agree.
@private func candidate(s: Scope, fn: Int, args: Symbols, expected: String) -> Candidate {
    let a = s.analysis;
    let t = a.tree;
    let params = parameters(t, fn);
    let generic = "";
    let bound = "";
    let rule = "";
    let defaults = 0;
    let cost = 0;
    let converted = 0;
    let used = 0;
    let bad = Candidate(-1, "", "");
    let result = annotation(t, fn, "result");
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        let target = annotation(t, param, "type");
        if (target == "Type") {
            generic = declName(t, param);
            rule = constraintName(t, param);
            if (result == generic && expected != "" && expected != "_") { bound = expected; }
            continue;
        }
        if (used >= args.size()) {
            if (childOf(t, param, "defaultValue") == 0) { return bad; }
            defaults++;
            continue;
        }
        let arg = args.getOr(used, 0);
        used++;
        let actual = a.types.getOr(arg, "");
        if (actual == "") { return bad; }
        if (target == generic && generic != "") {
            if (bound == "") { bound = actual; }
            if (bound != actual && argumentCost(s, arg, actual, bound) < 0) { return bad; }
            target = bound;
        }
        let rank = argumentCost(s, arg, actual, target);
        if (rank < 0) { return bad; }
        if (rank > 0) { converted++; cost += rank; }
    }
    if (used != args.size()) { return bad; }
    let score = (cost + converted + defaults) * 3;
    if (generic != "") {
        if (bound == "" || !satisfies(rule, bound)) { return bad; }
        if (result == generic) { result = bound; }
        if (rule == "") { score += 2; } else { score++; }
    }
    return Candidate(score, result, bound);
}

@private func callType(s: Scope, id: Int, expected: String) -> String {
    let a = s.analysis;
    let t = a.tree;
    let callee = childOf(t, id, "callee");
    let name = textOf(t, callee, "name");
    if (name == "") { return reject(s, callee, "Unsupported indirect call"); }
    if (localId(s, name, 0) != 0) { return reject(s, callee, "Not callable: " + name); }
    let args = makeSymbols();
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field == "arguments") { args.push(item.child); }
    }
    if (name == "cast" && args.size() == 2) {
        let target = canonicalType(textOf(t, args.getOr(0, 0), "name"));
        let value = inferExpr(s, args.getOr(1, 0));
        if (numericWidth(target) > 0 && numericWidth(value) > 0) { return target; }
        return reject(s, id, "Invalid cast");
    }
    for (let i = 0; i < args.size(); i++) { inferExpr(s, args.getOr(i, 0)); }
    if (numericWidth(canonicalType(name)) > 0 && args.size() == 1) {
        if (numericWidth(a.types.getOr(args.getOr(0, 0), "")) == 0) { return reject(s, id, "Invalid conversion"); }
        return canonicalType(name);
    }
    if (name == "len" && args.size() == 1) {
        let ty = a.types.getOr(args.getOr(0, 0), "");
        if (ty == "String" || arrayElement(ty) != "") { return "Int"; }
    }
    let record = recordFor(s, name);
    if (record != 0) {
        let body = childOf(t, record, "body");
        let fields = astNode(t, body);
        if (fields.count != args.size()) { return reject(s, id, "Wrong field count: " + name); }
        for (let i = 0; i < fields.count; i++) {
            let field = astAt(t, body, i);
            let arg = args.getOr(i, 0);
            requireType(s, arg, a.types.getOr(arg, ""), annotation(t, field.child, "type"), "Field type mismatch");
        }
        a.bindings.put(callee, record);
        return name;
    }
    let best = -1;
    let selected = 0;
    let instance = "";
    let result = "";
    let tied = false;
    let found = 0;
    let only = 0;
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (declName(t, fn) != name || !visibleDecl(s, fn)) { continue; }
        found++;
        only = fn;
        let matchResult = candidate(s, fn, args, expected);
        if (matchResult.score < 0) { continue; }
        if (best < 0 || matchResult.score < best) {
            best = matchResult.score;
            result = matchResult.result;
            selected = fn;
            instance = matchResult.bound;
            tied = false;
        } else if (matchResult.score == best) { tied = true; }
    }
    if (found == 0) { return reject(s, callee, "Unknown function: " + name); }
    if (selected == 0 && found == 1) {
        let params = parameters(t, only);
        if (params.size() == args.size()) {
            for (let i = 0; i < args.size(); i++) {
                let arg = args.getOr(i, 0);
                let target = annotation(t, params.getOr(i, 0), "type");
                if (kindOf(t, arg) == "IntLiteral" && numericWidth(target) > 0 && !floating(target)
                    && argumentCost(s, arg, a.types.getOr(arg, ""), target) < 0) {
                    return reject(s, id, "Integer literal out of range");
                }
                if (target == "Type") { break; }
                if (argumentCost(s, arg, a.types.getOr(arg, ""), target) < 0) {
                    return reject(s, arg, "Argument type mismatch: " + declName(t, params.getOr(i, 0)));
                }
            }
        }
    }
    if (selected == 0) { return reject(s, id, "No matching overload: " + name); }
    if (tied) { return reject(s, id, "Ambiguous overload: " + name); }
    if (instance != "" && s.checking) {
        let seen = false;
        for (let i = 0; i < a.instances.size(); i++) {
            let old = a.instances.getOr(i, Instance(0, ""));
            if (old.fn == selected && old.actual == instance) { seen = true; break; }
        }
        if (!seen) { a.instances.push(Instance(selected, instance)); }
    }
    a.bindings.put(callee, selected);
    return result;
}

@private func assignment(s: Scope, id: Int) -> String {
    let a = s.analysis;
    let t = a.tree;
    let target = childOf(t, id, "target");
    let op = textOf(t, id, "op");
    let value = childOf(t, id, "value");
    if (kindOf(t, target) != "Identifier") { return reject(s, target, "Unsupported assignment target"); }
    let expected = identifier(s, target, op != "=");
    let decl = a.bindings.getOr(target, 0);
    if (decl == 0) { return ""; }
    if (kindOf(t, decl) == "Parameter") { return reject(s, target, "Invalid assignment"); }
    if (kindOf(t, decl) == "ConstDecl") { return reject(s, target, "Cannot assign to constant"); }
    let actual = inferExpected(s, value, expected);
    if (op != "=") {
        actual = binaryType(op[0:len(op) - 1], expected, actual, s.inference);
        if (actual == "") { return reject(s, id, "Invalid compound assignment"); }
    }
    if (annotation(t, decl, "type") == "_" && s.inference && !s.checking) {
        let joined = commonType(expected, actual, true);
        if (joined == "" && actual != "") {
            report(a, decl, "Cannot infer type: " + declName(t, decl));
        } else if (joined != "") { a.types.put(decl, joined); expected = joined; }
    }
    requireType(s, value, actual, expected, "Invalid assignment");
    s.assigned.add(decl);
    a.types.put(target, expected);
    return expected;
}

@private func expressionType(s: Scope, id: Int, expected: String) -> String {
    let t = s.analysis.tree;
    let kind = kindOf(t, id);
    if (kind == "Identifier") { return identifier(s, id, true); }
    if (kind == "IntLiteral") {
        let literal = astGet(t, id, "value");
        if (!fitsLiteral(literal.number, "Int")) { return "Int64"; }
        return "Int";
    }
    if (kind == "WideIntLiteral") { return "UInt64"; }
    if (kind == "BoolLiteral") { return "Bool"; }
    if (kind == "StringLiteral") { return "String"; }
    if (kind == "FloatLiteral") { return "Float"; }
    if (kind == "ListNode") {
        let node = astNode(t, id);
        let element = arrayElement(expected);
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            let actual = inferExpected(s, item.child, element);
            if (element == "") { element = actual; }
            else if (argumentCost(s, item.child, actual, element) < 0) {
                return reject(s, item.child, "Array element type mismatch");
            }
        }
        if (element == "" || element == "Void" || arrayElement(element) != "") {
            return reject(s, id, "Cannot infer array element type");
        }
        return "[" + element + ";" + toString(node.count) + "]";
    }
    if (kind == "IndexExpr") {
        let obj = inferExpr(s, childOf(t, id, "object"));
        let index = inferExpr(s, childOf(t, id, "indices"));
        let node = astNode(t, id);
        if (node.count != 2 || index != "Int") { return reject(s, id, "Expected one Int index"); }
        if (obj == "String") { return "UInt8"; }
        let element = arrayElement(obj);
        if (element == "") { return reject(s, id, "Expected array"); }
        return element;
    }
    if (kind == "IfExpr") {
        let test = childOf(t, id, "condition");
        if (inferExpr(s, test) != "Bool") { return reject(s, test, "Expected Bool"); }
        let left = conditionalScope(s);
        let right = conditionalScope(s);
        let yes = inferExpected(left, childOf(t, id, "thenValue"), expected);
        let no = inferExpected(right, childOf(t, id, "elseValue"), expected);
        for (let i = 0; i < s.locals.size(); i++) {
            let decl = s.locals.getOr(i, 0);
            if (left.assigned.contains(decl) && right.assigned.contains(decl)) { s.assigned.add(decl); }
        }
        let joined = commonType(yes, no, s.inference);
        if (joined == "") { return reject(s, id, "Incompatible branch types"); }
        return joined;
    }
    if (kind == "BlockExpr") {
        let body = astNode(t, childOf(t, id, "body"));
        if (body.count != 0) { return reject(s, id, "Unsupported statements in value block"); }
        return inferExpected(s, childOf(t, id, "result"), expected);
    }
    if (kind == "MemberExpr") {
        let owner = inferExpr(s, childOf(t, id, "object"));
        let member = childOf(t, id, "member");
        return fieldType(s, member, owner, textOf(t, member, "name"));
    }
    if (kind == "CallExpr") { return callType(s, id, expected); }
    if (kind == "AssignExpr") { return assignment(s, id); }
    let op = textOf(t, id, "op");
    if (kind == "BinaryExpr") {
        let left = childOf(t, id, "left");
        let right = childOf(t, id, "right");
        let x = inferExpr(s, left);
        let rhs = s;
        if (op == "&&" || op == "||") {
            let always = false;
            if (kindOf(t, left) == "BoolLiteral") {
                let v = astGet(t, left, "value");
                always = (op == "&&" && v.number != Int64(0)) || (op == "||" && v.number == Int64(0));
            }
            if (!always) { rhs = conditionalScope(s); }
        }
        let y = inferExpr(rhs, right);
        if (kindOf(t, left) == "IntLiteral" && argumentCost(s, left, x, y) == 1) { x = y; }
        if (kindOf(t, right) == "IntLiteral" && argumentCost(s, right, y, x) == 1) { y = x; }
        let result = binaryType(op, x, y, s.inference);
        if (result == "") { return reject(s, id, "Invalid operands for " + op + ": " + x + ", " + y); }
        return result;
    }
    if (kind == "UnaryExpr" || kind == "PostfixExpr") {
        let operand = childOf(t, id, "operand");
        let ty = inferExpr(s, operand);
        if (op == "!" && ty == "Bool") { return ty; }
        if (numericWidth(ty) > 0) {
            if (op == "-" || op == "+" || (op == "~" && !floating(ty))) { return ty; }
            if ((op == "++" || op == "--") && kindOf(t, operand) == "Identifier"
                && kindOf(t, s.analysis.bindings.getOr(operand, 0)) == "VarDecl") { return ty; }
        }
        return reject(s, id, "Invalid operand for " + op);
    }
    return reject(s, id, "Unsupported expression: " + kind);
}

func inferExpr(s: Scope, id: Int) -> String {
    return inferExpected(s, id, "");
}

func inferExpected(s: Scope, id: Int, expected: String) -> String {
    let result = expressionType(s, id, expected);
    s.analysis.types.put(id, result);
    return result;
}
