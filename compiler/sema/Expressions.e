import compiler.sema.Constraints;
import compiler.sema.Shapes;
import compiler.ast.Tree;
import compiler.sema.Model;
import compiler.sema.Types;
import std.strings;

@private func identifier(s: Scope, id: Int, read: Bool, expected: String = "") -> String {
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
        if (decl == 0 && read) { return functionReference(s, id, name, expected); }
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
    let layout = recordLayout(a, record);
    let family = applicationName(owner);
    if (family != "" && family != "Fn") {
        let template = genericRecord(s, family);
        if (template <= 0) { return reject(s, id, "Unknown record template: " + family); }
        let params = parameters(t, template);
        let parts = applicationParts(owner);
        if (params.size() != parts.size()) { return reject(s, id, "Wrong type argument count: " + family); }
        let bound = makeTypeArgs();
        for (let i = 0; i < params.size(); i++) {
            bound.put(textOf(t, params.getOr(i, 0), "name"), parts.getOr(i, ""));
        }
        layout = RecordLayout(childOf(t, template, "body"), bound);
    }
    let body = layout.body;
    let node = astNode(t, body);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, body, i);
        if (declName(t, item.child) == name) {
            a.bindings.put(id, item.child);
            return recordField(t, layout, item.child);
        }
    }
    return reject(s, id, "Unknown field " + owner + "." + name);
}

@private func lambdaType(s: Scope, id: Int, expected: String) -> String {
    let t = s.analysis.tree;
    let params = parameters(t, id);
    let context = fnParts(expected);
    if (context.size() > 0 && context.size() != params.size() + 1) {
        return reject(s, id, "Lambda parameter count mismatch");
    }
    let parts = makeTypeParts();
    let inner = Scope(s.analysis, s.unit, s.visible, s.locals.clone(), s.assigned.clone(),
                      "", s.inference, s.checking, 0, s.arguments);
    let start = s.locals.size();
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        let ty = substitute(s, annotation(t, param, "type"));
        let hint = context.getOr(i, "");
        if (ty == "_") { ty = hint; }
        if (ty == "" || ty == "_") { return reject(s, param, "Cannot infer lambda parameter"); }
        if (!knownType(s, ty) || ty == "Void" || (hint != "" && hint != "_" && hint != ty)) {
            return reject(s, param, "Lambda parameter type mismatch");
        }
        declareLocal(inner, start, param, ty, true);
        parts.push(ty);
    }
    let body = childOf(t, id, "body");
    let result = context.getOr(params.size(), "");
    let actual = inferExpected(inner, body, result);
    if (actual == "") { return ""; }
    if (result == "" || mentions(result, "_")) { result = actual; }
    else { requireType(inner, body, actual, result, "Lambda result type mismatch"); }
    parts.push(result);
    return fnName(parts);
}

@private func callbackHint(bound: TypeArgs, pattern: String) -> String {
    let hints = bound.clone();
    for (let i = 0; i < hints.size(); i++) {
        let key = hints.keyOr(i, "");
        if (hints.getOr(key, "") == "") { hints.put(key, "_"); }
    }
    return applyTypes(hints, pattern);
}

// Speculation must not publish bindings, diagnostics or nested instances.
@private func tryLambda(s: Scope, id: Int, expected: String) -> String {
    let a = s.analysis;
    let trial = Analysis(makeInstances(), a.imports, a.policies, a.tree, a.types.clone(),
                         a.bindings.clone(), a.functions, a.records, a.layouts, a.constants, makeIssues());
    let probe = Scope(trial, s.unit, s.visible, s.locals, s.assigned, s.result, s.inference, true, s.loops, s.arguments);
    let ty = lambdaType(probe, id, expected);
    if (trial.issues.size() > 0) { return ""; }
    return ty;
}

struct Candidate { let score: Int; let result: String; let bound: TypeArgs; }

@private func candidate(s: Scope, fn: Int, args: Symbols, expected: String) -> Candidate {
    let a = s.analysis;
    let t = a.tree;
    let params = parameters(t, fn);
    let bound = makeTypeArgs();

    let targets = makeTypeParts();
    let defaults = 0;
    let bad = Candidate(-1, "", makeTypeArgs());
    let result = annotation(t, fn, "result");
    let penalty = 0;
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        let target = annotation(t, param, "type");
        if (target == "Type") {
            let key = declName(t, param);
            let rule = constraintName(t, param);
            bound.put(key, "");

            if (penalty == 0) { penalty = 2; }
            if (rule != "") { penalty = 1; }
        } else if (targets.size() < args.size()) {
            targets.push(target);
        } else {
            if (childOf(t, param, "defaultValue") == 0) { return bad; }
            defaults++;
        }
    }
    if (targets.size() != args.size()) { return bad; }

    // Fix nested and nonliteral occurrences first. An integer literal can
    // then adopt a narrower type regardless of its argument position.
    if (bound.size() > 0) {
        for (let phase = 0; phase < 3; phase++) {
            for (let i = 0; i < args.size(); i++) {
                let arg = args.getOr(i, 0);
                if (kindOf(t, arg) == "LambdaExpr") { continue; }
                let pattern = targets.getOr(i, "");
                let ty = a.types.getOr(arg, "");
                if (ty == "") { return bad; }
                if (!bound.contains(pattern)) {
                    if (phase == 0 && !scalarType(pattern) && !matchShape(bound, pattern, ty)) { return bad; }
                    continue;
                }
                let literal = kindOf(t, arg) == "IntLiteral";
                if ((phase == 1 && !literal) || (phase == 2 && literal)) {
                    let previous = bound.getOr(pattern, "");
                    if (previous == "") { bound.put(pattern, ty); }
                    else if (!literal && previous != ty) {
                        let joined = commonType(previous, ty, s.inference);
                        if (joined == "") { return bad; }
                        bound.put(pattern, joined);
                    }
                }
            }
            if (phase == 1 && expected != "" && !mentions(expected, "_")) {
                if (bound.contains(result)) {
                    if (bound.getOr(result, "") == "") { bound.put(result, expected); }
                } else if (!scalarType(result) && !matchShape(bound, result, expected)) { return bad; }
            }
        }
        // A later callback can supply the input type of an earlier one.
        // Each productive iteration binds at least one previously unknown type.
        for (let pass = 0; pass <= bound.size(); pass++) {
            let prior = bound.clone();
            for (let i = 0; i < args.size(); i++) {
                let arg = args.getOr(i, 0);
                if (kindOf(t, arg) != "LambdaExpr") { continue; }
                let pattern = targets.getOr(i, "");
                let ty = tryLambda(s, arg, callbackHint(bound, pattern));
                if (ty != "" && !matchShape(bound, pattern, ty)) { return bad; }
            }
            if (sameTypes(prior, bound)) { break; }
        }
        for (let i = 0; i < params.size(); i++) {
            let p = params.getOr(i, 0);
            if (annotation(t, p, "type") != "Type") { continue; }
            let ty = bound.getOr(declName(t, p), "");
            let constraint = checkPredicate(t, p, ty);
            if (ty == "" || !constraint.matches) { return bad; }
        }
    }
    let cost = 0;
    for (let i = 0; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        let target = applyTypes(bound, targets.getOr(i, ""));
        if (kindOf(t, arg) == "LambdaExpr") {
            if (tryLambda(s, arg, target) != target) { return bad; }
            continue;
        }
        let rank = argumentCost(s, arg, a.types.getOr(arg, ""), target);
        if (rank < 0) { return bad; }
        if (rank > 0) { cost += rank + 1; }
    }
    return Candidate((cost + defaults) * 3 + penalty, applyTypes(bound, result), bound);
}

// Match only bare type variables and nested record applications. Pointer
// and array fields are checked after inference, as in recordConstructor.
@private func bindField(s: Scope, id: Int, family: String, bound: TypeArgs, pattern: String, actual: String) -> Bool {
    if (bound.contains(pattern)) {
        let previous = bound.getOr(pattern, "");
        if (previous != "" && previous != actual) {
            reject(s, id, "Conflicting types for " + family + "." + pattern);
            return false;
        }
        bound.put(pattern, actual);
        return true;
    }
    let nested = applicationName(pattern);
    if (nested == "" || nested == "Fn") { return true; }
    let left = applicationParts(pattern);
    let right = applicationParts(actual);
    if (nested != applicationName(actual) || left.size() != right.size()) {
        reject(s, id, "Expected record application: " + nested);
        return false;
    }
    for (let i = 0; i < left.size(); i++) {
        if (!bindField(s, id, family, bound, left.getOr(i, ""), right.getOr(i, ""))) { return false; }
    }
    return true;
}

@private func constructGeneric(s: Scope, id: Int, family: Int, args: Symbols) -> String {
    let a = s.analysis;
    let t = a.tree;
    let name = declName(t, family);
    let params = parameters(t, family);
    let bound = makeTypeArgs();
    for (let i = 0; i < params.size(); i++) {
        bound.put(textOf(t, params.getOr(i, 0), "name"), "");
    }
    let body = childOf(t, family, "body");
    let fields = astNode(t, body);
    let values = makeNodeRefs();
    let named = false;
    // Evaluate in source order even when named arguments reorder fields.
    for (let i = 0; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        let index = i;
        if (kindOf(t, arg) == "NamedArg") {
            named = true;
            let key = textOf(t, arg, "name");
            index = 0;
            while (index < fields.count) {
                let item = astAt(t, body, index);
                if (declName(t, item.child) == key) { break; }
                index++;
            }
            if (index == fields.count) { return reject(s, arg, "Unknown field: " + key); }
            arg = childOf(t, arg, "value");
        } else if (named) { return reject(s, arg, "Positional argument after named argument"); }
        if (index >= fields.count) { return reject(s, arg, "Too many arguments: " + name); }
        let item = astAt(t, body, index);
        let field = item.child;
        if (values.contains(field)) { return reject(s, arg, "Duplicate argument: " + declName(t, field)); }
        values.put(field, arg);
        if (kindOf(t, arg) == "NullLiteral") { continue; }
        let actual = inferExpr(s, arg);
        if (!bindField(s, arg, name, bound, annotation(t, field, "type"), actual)) { return ""; }
    }
    let parts = makeTypeParts();
    for (let i = 0; i < params.size(); i++) {
        let key = textOf(t, params.getOr(i, 0), "name");
        let ty = bound.getOr(key, "");
        if (ty == "") { return reject(s, id, "Cannot infer type argument: " + name + "." + key); }
        parts.push(ty);
    }
    let layout = RecordLayout(body, bound);
    let seen = makeTypeArgs();
    for (let i = 0; i < fields.count; i++) {
        let item = astAt(t, body, i);
        let key = declName(t, item.child);
        if (seen.contains(key)) { return reject(s, id, "Duplicate field: " + name + "." + key); }
        seen.put(key, key);
        let arg = values.getOr(item.child, 0);
        if (arg == 0) { return reject(s, id, "Missing argument: " + key); }
        let target = recordField(t, layout, item.child);
        if (target == "Void") { return reject(s, id, "Void field: " + key); }
        if (!knownType(s, target)) { return reject(s, item.child, "Unknown type: " + target); }
        if (kindOf(t, arg) == "NullLiteral") {
            if (pointerBase(target) == "") { return reject(s, arg, "Argument type mismatch: " + key); }
            a.types.put(arg, target);
        }
        requireType(s, arg, a.types.getOr(arg, ""), target, "Argument type mismatch: " + key);
    }
    a.bindings.put(childOf(t, id, "callee"), family);
    return application(name, parts);
}

@private func callType(s: Scope, id: Int, expected: String) -> String {
    let a = s.analysis;
    let t = a.tree;
    let callee = childOf(t, id, "callee");
    let name = textOf(t, callee, "name");

    let args = makeSymbols();
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field == "arguments") { args.push(item.child); }
    }
    if (name == "" || localId(s, name, 0) != 0) {
        let ty = inferExpr(s, callee);
        let parts = fnParts(ty);
        if (parts.size() == 0) { return reject(s, callee, "Not callable: " + name); }
        if (parts.size() != args.size() + 1) { return reject(s, id, "Wrong argument count"); }
        for (let i = 0; i < args.size(); i++) {
            let arg = args.getOr(i, 0);
            let target = parts.getOr(i, "");
            let actual = inferExpected(s, arg, target);
            requireType(s, arg, actual, target, "Argument type mismatch");
        }
        return parts.getOr(args.size(), "");
    }
    if (name == "cast" && args.size() == 2) {
        let target = canonicalType(textOf(t, args.getOr(0, 0), "name"));
        let value = inferExpr(s, args.getOr(1, 0));
        if (numericWidth(target) > 0 && numericWidth(value) > 0) { return target; }
        return reject(s, id, "Invalid cast");
    }
    // Resolve visibility before inspecting arguments of an inaccessible function.
    let family = genericRecord(s, name);
    if (family < 0) { return reject(s, id, "Ambiguous record template: " + name); }
    if (family > 0) { return constructGeneric(s, id, family, args); }
    let record = recordFor(s, name);
    let overloads = makeSymbols();
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (declName(t, fn) == name && visibleDecl(s, fn)) { overloads.push(fn); }
    }
    let found = overloads.size();
    if (found == 0 && record == 0 && name != "len" && numericWidth(canonicalType(name)) == 0) {
        return reject(s, callee, "Unknown function: " + name);
    }
    for (let i = 0; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        if (kindOf(t, arg) != "LambdaExpr") { inferExpr(s, arg); }
    }
    if (numericWidth(canonicalType(name)) > 0 && args.size() == 1) {
        if (numericWidth(a.types.getOr(args.getOr(0, 0), "")) == 0) { return reject(s, id, "Invalid conversion"); }
        return canonicalType(name);
    }
    if (name == "len" && args.size() == 1) {
        let ty = a.types.getOr(args.getOr(0, 0), "");
        if (ty == "String" || arrayElement(ty) != "") { return "Int"; }
    }
    if (record != 0) {
        let layout = recordLayout(a, record);
        let body = layout.body;
        let fields = astNode(t, body);
        if (fields.count < args.size()) { return reject(s, id, "Too many arguments: " + name); }
        if (fields.count > args.size()) {
            let missing = astAt(t, body, args.size());
            return reject(s, id, "Missing argument: " + declName(t, missing.child));
        }
        for (let i = 0; i < fields.count; i++) {
            let field = astAt(t, body, i);
            let arg = args.getOr(i, 0);
            requireType(s, arg, a.types.getOr(arg, ""), recordField(t, layout, field.child), "Argument type mismatch: " + declName(t, field.child));
        }
        a.bindings.put(callee, record);
        return name;
    }
    let best = -1;
    let selected = 0;
    let instance = makeTypeArgs();
    let result = "";
    let tied = false;
    let only = 0;
    for (let i = 0; i < found; i++) {
        let fn = overloads.getOr(i, 0);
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
    let selectedParams = parameters(t, selected);
    let used = 0;
    for (let i = 0; i < selectedParams.size() && used < args.size(); i++) {
        let formal = annotation(t, selectedParams.getOr(i, 0), "type");
        if (formal == "Type") { continue; }
        let arg = args.getOr(used, 0);
        if (kindOf(t, arg) == "LambdaExpr") { inferExpected(s, arg, applyTypes(instance, formal)); }
        used++;
    }
    return bindFunction(s, callee, selected, instance, result);
}

@private func bindFunction(s: Scope, id: Int, selected: Int, instance: TypeArgs, result: String) -> String {
    let a = s.analysis;
    if (instance.size() > 0 && s.checking) {
        let seen = false;
        for (let i = 0; i < a.instances.size(); i++) {
            let old = a.instances.getOr(i, Instance(0, makeTypeArgs()));
            if (old.fn == selected && sameTypes(old.actual, instance)) { seen = true; break; }
        }
        if (!seen) {
            if (a.instances.size() >= 1024) { return reject(s, id, "Generic specialization limit exceeded"); }
            a.instances.push(Instance(selected, instance));
        }
    }
    a.bindings.put(id, selected);
    return result;
}

@private func assignElement(s: Scope, id: Int, element: String, op: String, value: Int) -> String {
    let assigned = inferExpected(s, value, element);
    if (op != "=") { assigned = binaryType(op[0:len(op) - 1], element, assigned, s.inference); }
    if (assigned == "") { return reject(s, id, "Invalid assignment"); }
    requireType(s, value, assigned, element, "Invalid assignment");
    return element;
}

@private func assignment(s: Scope, id: Int) -> String {
    let a = s.analysis;
    let t = a.tree;
    let target = childOf(t, id, "target");
    let op = textOf(t, id, "op");
    let value = childOf(t, id, "value");
    if (kindOf(t, target) == "IndexExpr") {
        let element = inferExpr(s, target);
        let base = childOf(t, target, "object");
        while (kindOf(t, base) == "IndexExpr") { base = childOf(t, base, "object"); }
        let decl = a.bindings.getOr(base, 0);
        if (kindOf(t, base) != "Identifier" || kindOf(t, decl) != "VarDecl"
            || arrayElement(a.types.getOr(childOf(t, target, "object"), "")) == "") {
            return reject(s, target, "Invalid assignment");
        }
        return assignElement(s, id, element, op, value);
    }
    if (kindOf(t, target) == "UnaryExpr" && textOf(t, target, "op") == "*") {
        let ptr = inferExpr(s, childOf(t, target, "operand"));
        let element = pointerBase(ptr);
        if (element == "" || startsWith(ptr, "*const ")) { return reject(s, target, "Invalid assignment"); }
        return assignElement(s, id, element, op, value);
    }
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

// A negative length denotes a string whose byte length is unknown.
@private func outsideBounds(t: AstTree, index: Int, length: Int) -> Bool {
    let negative = kindOf(t, index) == "UnaryExpr" && textOf(t, index, "op") == "-";
    let pos = index;
    if (negative) { pos = childOf(t, index, "operand"); }
    if (kindOf(t, pos) == "WideIntLiteral") { return length >= 0 || negative; }
    if (kindOf(t, pos) != "IntLiteral") { return false; }
    let number = astGet(t, pos, "value").number;
    return (negative && number > Int64(0)) || (length >= 0 && number >= Int64(length));
}

@private func expressionType(s: Scope, id: Int, expected: String) -> String {
    let t = s.analysis.tree;
    let kind = kindOf(t, id);
    if (kind == "LambdaExpr") { return lambdaType(s, id, expected); }
    if (kind == "Identifier") { return identifier(s, id, true, expected); }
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
        if (element == "_") { element = ""; }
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
        let pos = childOf(t, id, "indices");
        let index = inferExpr(s, pos);
        let node = astNode(t, id);
        if (node.count != 2 || numericWidth(index) == 0 || floating(index)) { return reject(s, id, "Expected integer index"); }
        let base = childOf(t, id, "object");
        if (obj == "String") {
            let size = -1;
            if (kindOf(t, base) == "StringLiteral") { size = len(textOf(t, base, "value")); }
            if (outsideBounds(t, pos, size)) { return reject(s, id, "String index out of bounds"); }
            return "UInt8";
        }
        let element = arrayElement(obj);
        if (element == "") { return reject(s, id, "Expected array"); }
        let length = parseInt(obj[len(element) + 2:len(obj) - 1]);
        if (length.ok && outsideBounds(t, pos, length.value)) {
            return reject(s, id, "Array index out of bounds");
        }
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
        if (op == "*" && pointerBase(ty) != "") { return pointerBase(ty); }
        if (op == "&" && kindOf(t, operand) == "Identifier" && ty != "") {
            let decl = s.analysis.bindings.getOr(operand, 0);
            if (kindOf(t, decl) == "VarDecl") { return "*" + ty; }
            return "*const " + ty;
        }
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

// A partial Fn annotation can supply evidence from either side of the arrow.
@private func functionReference(s: Scope, id: Int, name: String, expected: String) -> String {
    let a = s.analysis;
    let t = a.tree;
    let found = false;
    let tied = false;
    let selected = 0;
    let result = "";
    let instance = makeTypeArgs();
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (declName(t, fn) != name || !visibleDecl(s, fn)) { continue; }
        found = true;
        let params = parameters(t, fn);
        let parts = makeTypeParts();
        let bound = makeTypeArgs();
        for (let j = 0; j < params.size(); j++) {
            let p = params.getOr(j, 0);
            let ty = annotation(t, p, "type");
            if (ty == "Type") { bound.put(declName(t, p), ""); }
            else { parts.push(ty); }
        }
        parts.push(annotation(t, fn, "result"));
        let signature = fnName(parts);
        if (expected != "" && !matchShape(bound, signature, expected)) { continue; }
        let valid = true;
        for (let j = 0; j < params.size(); j++) {
            let p = params.getOr(j, 0);
            if (annotation(t, p, "type") != "Type") { continue; }
            let ty = bound.getOr(declName(t, p), "");
            let constraint = checkPredicate(t, p, ty);
            if (ty == "" || !constraint.matches) { valid = false; break; }
        }
        if (!valid) { continue; }
        if (selected != 0) {
            if ((instance.size() == 0) == (bound.size() == 0)) { tied = true; continue; }
            if (instance.size() == 0) { continue; }
        }
        tied = false;
        selected = fn;
        instance = bound;
        result = applyTypes(bound, signature);
    }
    if (!found) { return reject(s, id, "Unbound variable: " + name); }
    if (selected == 0) { return reject(s, id, "No overload matches Fn type: " + name); }
    if (tied) { return reject(s, id, "Ambiguous function reference: " + name); }
    return bindFunction(s, id, selected, instance, result);
}
