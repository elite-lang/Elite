import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.typesystem.types.Types;
import compiler.typesystem.inference.Shapes;

// Constraints are syntax references, not precomputed booleans. Each invocation
// may use a different receiver (for example, a projected field type).
struct RuleValue { let kind: String; let text: String; let number: Int; }
specialize RuleLocals = std.Map(String, RuleValue);
struct RuleFrame {
    let scope: Scope;
    let locals: RuleLocals;
    let test: Fn(Int, String, Bool);
    let depth: Int;
}

@private func invalid(f: RuleFrame, id: Int, message: String) -> RuleValue {
    reject(f.scope, id, message);
    return RuleValue("error", "", 0);
}

@private func truth(value: Bool) -> RuleValue {
    if (value) { return RuleValue("Bool", "", 1); }
    return RuleValue("Bool", "", 0);
}

@private func fieldAt(f: RuleFrame, id: Int, ty: String, index: Int, key: String) -> String {
    let s = f.scope;
    let t = s.analysis.tree;
    let layout = layoutForType(s, id, ty);
    let body = layout.body;
    let fields = astNode(t, body);
    for (let i = 0; i < fields.count; i++) {
        let field = astAt(t, body, i);
        if (i != index && (index >= 0 || declName(t, field.child) != key)) { continue; }
        return recordField(t, layout, field.child);
    }
    if (index >= 0) { reject(s, id, "Field index out of bounds"); }
    return "";
}

@private func invoke(f: RuleFrame, id: Int) -> RuleValue {
    let a = f.scope.analysis;
    let t = a.tree;
    let name = textOf(t, childOf(t, id, "callee"), "name");
    let call = astNode(t, id);
    let count = call.count - 1;
    let selected = a.bindings.getOr(childOf(t, id, "callee"), 0);
    if (kindOf(t, selected) == "FunctionDecl") {
        // Only fold calls already resolved by semantic analysis. Do not
        // implicitly capture caller locals inside a function body.
        let params = parameters(t, selected);
        let locals = makeRuleLocals();
        let used = 0;
        for (let i = 0; i < params.size(); i++) {
            let p = params.getOr(i, 0);
            if (annotation(t, p, "type") == "Type") { continue; }
            let item = astGet(t, id, "arguments", used);
            if (item.child == 0) { return invalid(f, id, "Expected constant argument"); }
            let value = expression(f, item.child);
            if (value.kind == "error") { return value; }
            locals.put(declName(t, p), value);
            used++;
        }
        let body = childOf(t, selected, "body");
        let block = astNode(t, body);
        if (count != used || block.count != 1 || kindOf(t, childOf(t, body, "statements")) != "ReturnStmt" || f.depth >= 32) {
            return invalid(f, id, "Unsupported compile-time call");
        }
        let inner = RuleFrame(f.scope, locals, f.test, f.depth + 1);
        return execute(inner, body);
    }
    let arg = childOf(t, id, "arguments");
    let x = expression(f, arg);
    let rule = f.locals.getOr(name, RuleValue("", "", 0));
    if (rule.kind == "Constraint" && count == 1 && x.kind == "Type") {
        let test = f.test;
        return truth(test(rule.number, x.text));
    }
    if (x.kind == "Constraint" && count == 1) {
        // Only helpers defined in the predicate's module may forward rules.
        for (let i = 0; i < a.functions.size(); i++) {
            let fn = a.functions.getOr(i, 0);
            if (fileOf(t, fn) != fileOf(t, id) || declName(t, fn) != name || !hasModifier(t, fn, "comptime")) { continue; }
            let params = parameters(t, fn);
            let p = params.getOr(0, 0);
            if (params.size() != 1 || annotation(t, p, "type") != "Constraint" || annotation(t, fn, "result") != "Constraint") { continue; }
            if (f.depth >= 32) { return invalid(f, id, "Constraint recursion limit"); }
            let locals = makeRuleLocals();
            locals.put(declName(t, p), x);
            let nested = RuleFrame(f.scope, locals, f.test, f.depth + 1);
            let forwarded = execute(nested, childOf(t, fn, "body"));
            if (forwarded.kind == "Constraint") { return forwarded; }
            return invalid(f, id, "Expected Constraint result");
        }
    }
    if (x.kind != "Type") { return invalid(f, id, "Expected reflected type"); }
    if (name == "fields" && count == 1) { return RuleValue("fields", x.text, 0); }
    if (name == "typeArgumentCount" || name == "typeArgument") {
        let parts = makeTypeParts();
        let family = familyName(x.text);
        if (family != "" && genericRecord(f.scope, family) > 0) {
            parts = typeParts(x.text);
        } else {
            // Named specializations keep their arguments on the declaration.
            let record = recordFor(f.scope, x.text);
            if (kindOf(t, record) == "RecordSpecialization") {
                let spec = astNode(t, record);
                for (let i = 0; i < spec.count; i++) {
                    let item = astAt(t, record, i);
                    if (item.field == "arguments") { parts.push(typeSyntax(t, item.child)); }
                }
            }
        }
        if (name == "typeArgumentCount" && count == 1) { return RuleValue("Int", "", parts.size()); }
        if (name == "typeArgument" && count == 2) {
            let index = astGet(t, id, "arguments", 1);
            let n = expression(f, index.child);
            if (n.kind != "Int" || n.number < 0 || n.number >= parts.size()) {
                return invalid(f, id, "Type argument index out of bounds");
            }
            return RuleValue("Type", parts.getOr(n.number, ""), 0);
        }
    }
    if (count == 2 || count == 3) {
        let second = astGet(t, id, "arguments", 1);
        let y = expression(f, second.child);
        if (name == "sameType" && count == 2 && y.kind == "Type") { return truth(x.text == y.text); }
        if (name == "hasField" && y.kind == "String") {
            let field = fieldAt(f, id, x.text, -1, y.text);
            if (count == 2) { return truth(field != ""); }
            let third = astGet(t, id, "arguments", 2);
            let expected = expression(f, third.child);
            if (expected.kind == "Type") { return truth(field == expected.text); }
        }
    }
    return invalid(f, id, "Unsupported reflection call: " + name);
}

@private func expression(f: RuleFrame, id: Int) -> RuleValue {
    let t = f.scope.analysis.tree;
    let kind = kindOf(t, id);
    if (kind == "Identifier") {
        let name = textOf(t, id, "name");
        if (f.locals.contains(name)) { return f.locals.getOr(name, RuleValue("", "", 0)); }
        let ty = canonicalType(name);
        if (knownType(f.scope, ty)) { return RuleValue("Type", ty, 0); }
        return invalid(f, id, "Compile-time evaluation: cannot access runtime storage");
    }
    if (kind == "StringLiteral") { return RuleValue("String", textOf(t, id, "value"), 0); }
    if (kind == "BoolLiteral" || kind == "IntLiteral") {
        let value = astGet(t, id, "value");
        if (kind == "BoolLiteral") { return truth(value.number != Int64(0)); }
        if (fitsLiteral(value.number, "Int")) { return RuleValue("Int", "", Int(value.number)); }
    }
    if (kind == "CallExpr") { return invoke(f, id); }
    if (kind == "UnaryExpr" && textOf(t, id, "op") == "!") {
        let x = expression(f, childOf(t, id, "operand"));
        if (x.kind == "Bool") { return truth(x.number == 0); }
    }
    if (kind == "BinaryExpr") {
        let op = textOf(t, id, "op");
        let x = expression(f, childOf(t, id, "left"));
        if (op == "&&" && x.kind == "Bool" && x.number == 0) { return x; }
        if (op == "||" && x.kind == "Bool" && x.number != 0) { return x; }
        let y = expression(f, childOf(t, id, "right"));
        if (x.kind == "Bool" && y.kind == "Bool" && (op == "&&" || op == "||")) { return y; }
        if (x.kind == "Int" && y.kind == "Int") {
            if ((op == "/" || op == "%") && y.number == 0) {
                return invalid(f, id, "Compile-time evaluation: division by zero");
            }
            if (op == "+") { return RuleValue("Int", "", x.number + y.number); }
            if (op == "-") { return RuleValue("Int", "", x.number - y.number); }
            if (op == "*") { return RuleValue("Int", "", x.number * y.number); }
            if (op == "/" || op == "%") {
                if (x.number == -2147483647 - 1 && y.number == -1) { return invalid(f, id, "Integer division overflow"); }
                if (op == "/") { return RuleValue("Int", "", x.number / y.number); }
                return RuleValue("Int", "", x.number % y.number);
            }
        }
        if (x.kind == y.kind && (op == "==" || op == "!=")) {
            return truth((x.text == y.text && x.number == y.number) == (op == "=="));
        }
    }
    if (kind == "MemberExpr" && textOf(t, childOf(t, id, "member"), "name") == "type") {
        let access = childOf(t, id, "object");
        if (kindOf(t, access) == "IndexExpr") {
            let fields = expression(f, childOf(t, access, "object"));
            let index = expression(f, childOf(t, access, "indices"));
            if (fields.kind == "fields" && index.kind == "Int") {
                return RuleValue("Type", fieldAt(f, id, fields.text, index.number, ""), 0);
            }
        }
    }
    return invalid(f, id, "Unsupported predicate expression: " + kind);
}

@private func execute(f: RuleFrame, body: Int) -> RuleValue {
    let t = f.scope.analysis.tree;
    let block = astNode(t, body);
    for (let i = 0; i < block.count; i++) {
        let item = astAt(t, body, i);
        let id = item.child;
        let kind = kindOf(t, id);
        if (kind == "ReturnStmt") { return expression(f, childOf(t, id, "value")); }
        if (kind == "VarDecl") {
            let value = expression(f, childOf(t, id, "initializer"));
            let ty = annotation(t, id, "type");
            if (ty != "" && ty != value.kind) { return invalid(f, id, "Predicate initializer mismatch"); }
            f.locals.put(declName(t, id), value);
        } else if (kind == "IfStmt") {
            let condition = expression(f, childOf(t, id, "condition"));
            if (condition.kind != "Bool") { return invalid(f, id, "Expected Bool"); }
            let branch = childOf(t, id, "thenBranch");
            if (condition.number == 0) { branch = childOf(t, id, "elseBranch"); }
            if (branch != 0) {
                let nested = RuleFrame(f.scope, f.locals.clone(), f.test, f.depth);
                let result = execute(nested, branch);
                if (result.kind != "") { return result; }
            }
        } else if (kind == "ForEachStmt") {
            let pack = expression(f, childOf(t, id, "iterable"));
            if (pack.kind != "Constraint[]") { return invalid(f, id, "Expected constraint list"); }
            let args = astNode(t, pack.number);
            let owner = f.scope.analysis.rules.getOr(pack.number, ReflectedRule("", 0));
            let params = parameters(t, owner.fn);
            for (let j = params.size() - 1; j < args.count; j++) {
                let arg = astAt(t, pack.number, j);
                let locals = f.locals.clone();
                locals.put(declName(t, id), RuleValue("Constraint", "", arg.child));
                let nested = RuleFrame(f.scope, locals, f.test, f.depth);
                let result = execute(nested, childOf(t, id, "body"));
                if (result.kind != "") { return result; }
            }
        } else { return invalid(f, id, "Unsupported predicate statement: " + kind); }
    }
    return RuleValue("", "", 0);
}

func runRule(s: Scope, id: Int, fn: Int, ty: String, test: Fn(Int, String, Bool)) -> Bool {
    let t = s.analysis.tree;
    let params = parameters(t, fn);
    let locals = makeRuleLocals();
    locals.put(declName(t, params.getOr(0, 0)), RuleValue("Type", ty, 0));
    for (let i = 1; i < params.size(); i++) {
        let p = params.getOr(i, 0);
        let arg = astAt(t, id, i);
        let kind = annotation(t, p, "type");
        let text = textOf(t, arg.child, "name");
        let index = arg.child;
        if (kind == "Type") { text = canonicalType(text); }
        if (kind == "Constraint[]") { index = id; }
        locals.put(declName(t, p), RuleValue(kind, text, index));
    }
    let frame = RuleFrame(s, locals, test, 0);
    let result = execute(frame, childOf(t, fn, "body"));
    if (result.kind != "Bool") { reject(s, id, "Expected Bool from type predicate"); return false; }
    return result.number != 0;
}

func checkConstant(s: Scope, id: Int) -> Void {
    let frame = RuleFrame(s, makeRuleLocals(), (n: Int, ty: String) => false, 0);
    let value = expression(frame, id);
    if (value.kind != "Int" && value.kind != "Bool" && value.kind != "String") {
        reject(s, id, "Expected scalar compile-time value");
    }
}
