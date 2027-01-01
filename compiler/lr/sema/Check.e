import compiler.lr.sema.Model;
import compiler.lr.sema.Types;
import compiler.lr.sema.Signatures;
import compiler.ast.Tree;
import std.strings;

@private func mismatch(c: Context, id: Int, actual: String, expected: String, reason: String) -> String {
    if (integerType(expected) && isLiteral(c.model, id)) {
        return report(c.model, id, "Integer literal out of range");
    }
    if (c.policy && width(actual) > 0 && width(expected) > 0) {
        return report(c.model, id, "No implicit conversion from " + actual + " to " + expected);
    }
    return report(c.model, id, reason);
}

@private func expect(c: Context, id: Int, expected: String, reason: String) -> String {
    let actual = infer(c, id, expected);
    if (actual == "" || expected == "" || expected == "_") { return actual; }
    if (hasHole(expected) && unify(expected, actual, makeSubstitutions())) { return actual; }
    if (argumentCost(c, id, actual, expected) < 0) { return mismatch(c, id, actual, expected, reason); }
    return expected;
}

@private func variable(c: Context, id: Int, name: String, expected: String) -> String {
    let m = c.model;
    let index = localIndex(c, name);
    if (index >= 0) {
        let local = localAt(c.locals, index);
        m.targets.put(id, local.id);
        if (local.type == "_") { return report(m, id, "Cannot infer type: " + name); }
        if (!local.initialized) { return report(m, id, "possibly uninitialized variable: " + name); }
        return local.type;
    }
    if (primitive(canonicalType(name))) { return "type:" + canonicalType(name); }
    if (c.substitutions.contains(name)) { return "type:" + c.substitutions.getOr(name, ""); }
    let ds = lookupName(c, name);
    let chosen = 0;
    let type = "";
    for (let i = 0; i < ds.size(); i++) {
        let d = declAt(ds, i);
        let kind = kindOf(m, d.id);
        if (kind == "FunctionDecl") {
            let sig = signature(m, d);
            let vars = makeSubstitutions();
            let fn = functionType(sig, vars);
            if (startsWith(expected, "Fn(")) {
                if (!unify(fn, expected, vars)) { continue; }
                let valid = true;
                for (let j = 0; j < sig.variables.size(); j++) {
                    if (!satisfiesRule(c, vars.getOr("$" + toString(j + 1), ""), sig.constraints.getOr(j, ""))) { valid = false; }
                }
                if (!valid) { continue; }
                fn = substitute(fn, vars);
            }
            if (chosen != 0) { return report(m, id, "Ambiguous function reference: " + name); }
            chosen = d.id;
            type = fn;
        } else if (kind == "ConstDecl" || kind == "VarDecl") {
            chosen = d.id;
            type = m.types.getOr(d.id, "");
            if (type == "") { return report(m, id, "Unbound variable: " + name); }
        } else if (kind == "StructDecl" || kind == "EnumDecl") {
            chosen = d.id;
            type = "type:" + qualified(d.space, d.name);
        }
    }
    if (chosen == 0) {
        if (ds.size() > 0 && startsWith(expected, "Fn(")) { return report(m, id, "No overload matches Fn: " + name); }
        return report(m, id, "Unbound variable: " + name);
    }
    m.targets.put(id, chosen);
    return type;
}

@private func checkCallback(c: Context, id: Int, type: String, args: AstIds) -> String {
    let m = c.model;
    if (!startsWith(type, "Fn(") && !startsWith(type, "CFn(")) { return report(m, id, "Expected function value"); }
    let parts = typeArgs(type);
    if (args.size() + 1 != parts.size()) { return report(m, id, "Wrong argument count"); }
    for (let i = 0; i < args.size(); i++) {
        expect(c, args.getOr(i, 0), parts.getOr(i, ""), "Argument type mismatch");
    }
    return parts.getOr(args.size(), "");
}

@private func fieldsOf(m: SemanticModel, decl: Int) -> AstIds {
    let body = child(m, decl, "body");
    let fields = makeAstIds();
    for (let i = 0; child(m, body, "statements", i) > 0; i++) {
        let item = child(m, body, "statements", i);
        if (kindOf(m, item) == "VarDecl") { fields.push(item); }
    }
    return fields;
}

// Candidate probes must not publish failing diagnostics, initialization
// changes, generic instantiations or references into the winning model.
@private func probe(c: Context) -> Context {
    let m = c.model;
    let trial = SemanticModel(m.tree, m.files, m.graph, m.declarations, m.types.clone(),
        m.targets.clone(), makeTypeNames(), m.checked.clone());
    return Context(trial, c.file, c.space, c.locals.clone(), c.substitutions, c.result, c.policy, c.depth, c.loops);
}

@private func solveDeferred(c: Context, s: Signature, vars: Substitutions, args: AstIds, types: TypeNames) -> String {
    let m = c.model;
    let problem = "";
    let progress = true;
    while (progress) {
        progress = false;
        problem = "";
        for (let i = 0; i < args.size(); i++) {
            if (types.getOr(i, "") != "deferred") { continue; }
            let id = args.getOr(i, 0);
            let pattern = s.types.getOr(i, "");
            let target = substitute(pattern, vars);
            let trial = probe(c);
            if (kindOf(m, id) == "LambdaExpr" && startsWith(target, "Fn(")) {
                let params = typeArgs(target);
                let count = params.size() - 1;
                let body = child(m, id, "body");
                for (let j = 0; j < count; j++) {
                    let p = child(m, id, "parameters", j);
                    if (p == 0) { return "Wrong lambda arity"; }
                    let syntax = child(m, p, "type");
                    let annotation = typeOfSyntax(trial, syntax);
                    let formal = params.getOr(j, "");
                    if (startsWith(formal, "$")) {
                        if (annotation != "_") { unify(formal, annotation, vars); }
                        else if (scalar(m, body, "name") == declName(m, p)) {
                            let result = params.getOr(count, "");
                            if (view(result).find("$") < 0) { unify(formal, result, vars); }
                        }
                    }
                }
                target = substitute(pattern, vars);
            }
            let context = target;
            if (startsWith(context, "$")) { context = ""; }
            let found = infer(trial, id, context);
            if (trial.model.errors.size() > 0 || found == "" || view(found).find("$") >= 0) {
                problem = "Cannot infer argument";
                continue;
            }
            if (view(target).find("$") >= 0 && !unify(target, found, vars)) { return "Conflicting type arguments"; }
            if (startsWith(pattern, "$") && hasHole(target) && unify(target, found, makeSubstitutions())) {
                vars.put(pattern, found);
            }
            types.set(i, found);
            progress = true;
        }
    }
    return problem;
}

@private func failed(reason: String) -> Match {
    return Match(-1, makeSubstitutions(), makeAstIds(), reason);
}

// Never share substitutions between candidates. Non-literals constrain
// variables first, then result context, then literals and conversion costs.
func matchCall(c: Context, s: Signature, args: AstIds, actual: TypeNames, expected: String) -> Match {
    let m = c.model;
    let vars = makeSubstitutions();
    let ordered = makeAstIds();
    let types = makeTypeNames();
    let first = 0;
    while (first < s.variables.size() && startsWith(actual.getOr(first, ""), "type:")) {
        let value = view(actual.getOr(first, ""));
        vars.put("$" + toString(first + 1), value.subview(5, value.size()).toString());
        first++;
    }
    for (let i = 0; i < s.params.size(); i++) { ordered.push(0); types.push(""); }
    for (let i = first; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        let index = i - first;
        if (kindOf(m, arg) == "NamedArg") {
            let name = scalar(m, arg, "name");
            index = 0;
            while (index < s.params.size() && declName(m, s.params.getOr(index, 0)) != name) { index++; }
            arg = child(m, arg, "value");
        }
        if (index >= ordered.size()) { return failed("Too many arguments"); }
        if (ordered.getOr(index, 0) != 0) { return failed("Duplicate argument"); }
        ordered.set(index, arg);
        types.set(index, actual.getOr(i, ""));
    }
    let score = 0;
    for (let i = 0; i < ordered.size(); i++) {
        let arg = ordered.getOr(i, 0);
        let param = s.params.getOr(i, 0);
        if (arg == 0) {
            if (child(m, param, "defaultValue") == 0) { return failed("Missing argument: " + declName(m, param)); }
            score += 3;
            continue;
        }
        let pattern = s.types.getOr(i, "");
        if (isLiteral(m, arg) || types.getOr(i, "") == "deferred" || view(pattern).find("$") < 0) { continue; }
        let actualType = types.getOr(i, "");
        if (!unify(pattern, actualType, vars)) {
            // Only inferred scalar parameters may widen. An explicit type
            // argument fixes the target and still needs a conversion check.
            if (!c.policy || !startsWith(pattern, "$")) { return failed("Conflicting type arguments"); }
            let fixed = false;
            for (let j = 0; j < first; j++) {
                if (pattern == "$" + toString(j + 1)) { fixed = true; }
            }
            if (!fixed) {
                let joined = commonType(vars.getOr(pattern, ""), actualType, true);
                if (joined == "") { return failed("Conflicting type arguments"); }
                vars.put(pattern, joined);
            }
        }
    }
    if (expected != "" && view(s.result).find("$") >= 0) {
        if (view(substitute(s.result, vars)).find("$") >= 0) { unify(s.result, expected, vars); }
    }
    for (let i = 0; i < ordered.size(); i++) {
        let pattern = s.types.getOr(i, "");
        if (isLiteral(m, ordered.getOr(i, 0)) && startsWith(pattern, "$") && !vars.contains(pattern)) {
            vars.put(pattern, types.getOr(i, ""));
        }
    }
    let deferred = solveDeferred(c, s, vars, ordered, types);
    if (deferred != "") { return failed(deferred); }
    for (let i = 0; i < ordered.size(); i++) {
        let arg = ordered.getOr(i, 0);
        if (arg == 0) { continue; }
        let pattern = s.types.getOr(i, "");
        let actualType = types.getOr(i, "");
        let cost = argumentCost(c, arg, actualType, substitute(pattern, vars));
        if (cost < 0) { return failed("Argument type mismatch: " + declName(m, s.params.getOr(i, 0))); }
        if (cost > 0) { score += (cost + 1) * 3; }
    }
    let generic = 0;
    for (let i = 0; i < s.variables.size(); i++) {
        let value = vars.getOr("$" + toString(i + 1), "");
        let rule = s.constraints.getOr(i, "");
        if (value == "") { return failed("Cannot infer type argument"); }
        if (!satisfiesRule(c, value, rule)) { return failed("Unsatisfied constraint: " + rule); }
        if (rule != "Type") { generic = 1; }
        else if (generic == 0) { generic = 2; }
    }
    return Match(score + generic, vars, ordered, "");
}

@private func call(c: Context, id: Int, expected: String) -> String {
    let m = c.model;
    let callee = child(m, id, "callee");
    let name = spelling(m, callee);
    let args = makeAstIds();
    for (let i = 0; child(m, id, "arguments", i) != 0; i++) { args.push(child(m, id, "arguments", i)); }
    if (name == "" || localIndex(c, name) >= 0) {
        return checkCallback(c, id, infer(c, callee, ""), args);
    }
    if (name == "cast" && args.size() == 2) {
        let target = canonicalType(spelling(m, args.getOr(0, 0)));
        let source = infer(c, args.getOr(1, 0), "");
        if (width(target) == 0 || width(source) == 0) { return report(m, id, "Invalid cast"); }
        return target;
    }
    let ds = lookupName(c, name);
    if (ds.size() == 0) { return report(m, id, "Unknown function: " + name); }
    let first = declAt(ds, 0);
    if (kindOf(m, first.id) == "StructDecl") {
        let fields = fieldsOf(m, first.id);
        if (args.size() != fields.size()) { return report(m, id, "Wrong argument count: " + name); }
        let owner = contextFor(m, first, makeSubstitutions(), "", c.depth);
        for (let i = 0; i < fields.size(); i++) {
            let type = typeOfSyntax(owner, child(m, fields.getOr(i, 0), "type"));
            expect(c, args.getOr(i, 0), type, "Argument type mismatch");
        }
        m.targets.put(id, first.id);
        return qualified(first.space, first.name);
    }
    let actual = makeTypeNames();
    for (let i = 0; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        if (kindOf(m, arg) == "NamedArg") { arg = child(m, arg, "value"); }
        if (kindOf(m, arg) == "LambdaExpr" || kindOf(m, arg) == "CallExpr") { actual.push("deferred"); }
        else { actual.push(infer(c, arg, "")); }
    }
    let best = -1;
    let chosen = -1;
    let tied = false;
    let reason = "No matching overload: " + name;
    let winner = Match(-1, makeSubstitutions(), makeAstIds(), "");
    for (let i = 0; i < ds.size(); i++) {
        let d = declAt(ds, i);
        if (kindOf(m, d.id) != "FunctionDecl" && kindOf(m, d.id) != "GenericStructDecl") { continue; }
        let s = signature(m, d);
        let candidate = matchCall(c, s, args, actual, expected);
        if (candidate.score < 0) {
            if (ds.size() == 1 && (s.variables.size() == 0 || startsWith(actual.getOr(0, ""), "type:"))) {
                reason = candidate.error;
            }
            continue;
        }
        if (best < 0 || candidate.score < best) {
            best = candidate.score;
            chosen = i;
            winner = candidate;
            tied = false;
        } else if (candidate.score == best) { tied = true; }
    }
    if (chosen < 0) { return report(m, id, reason); }
    if (tied) { return report(m, id, "Ambiguous overload: " + name); }
    let target = declAt(ds, chosen);
    let s = signature(m, target);
    for (let i = 0; i < winner.args.size(); i++) {
        let arg = winner.args.getOr(i, 0);
        if (arg == 0) { continue; }
        let type = substitute(s.types.getOr(i, ""), winner.vars);
        if (kindOf(m, arg) == "LambdaExpr" || kindOf(m, arg) == "CallExpr") { expect(c, arg, type, "Argument type mismatch"); }
        else if (isLiteral(m, arg)) { m.types.put(arg, type); }
    }
    m.targets.put(id, target.id);
    m.targets.put(callee, target.id);
    m.types.put(callee, functionType(s, winner.vars));
    if (s.variables.size() > 0 && kindOf(m, target.id) == "FunctionDecl") { checkFunction(m, s, winner.vars, c.depth + 1); }
    return substitute(s.result, winner.vars);
}

@private func binary(c: Context, id: Int) -> String {
    let m = c.model;
    let op = scalar(m, id, "op");
    let left = child(m, id, "left");
    let right = child(m, id, "right");
    let a = infer(c, left, "");
    let b = infer(c, right, "");
    if (width(a) == 0 || width(b) == 0) {
        let d = binaryOperator(c, op, a, b);
        if (d.id > 0) {
            m.targets.put(id, d.id);
            return typeOfSyntax(contextFor(m, d, makeSubstitutions(), "", c.depth), child(m, d.id, "result"));
        }
    }
    if (op == "&&" || op == "||") {
        if (a != "Bool" || b != "Bool") { return report(m, id, "Expected Bool"); }
        return "Bool";
    }
    if (op == "==" || op == "!=") {
        if (a == b || (startsWith(a, "type:") && startsWith(b, "type:"))) { return "Bool"; }
        if (width(a) == 0 || width(b) == 0) { return report(m, id, "Unsupported binary operation or operand types: " + op); }
    }
    if (a == "String" && b == "String" && op == "+") { return "String"; }
    if (literalFits(m, left, b)) { a = b; }
    if (literalFits(m, right, a)) { b = a; }
    let common = commonType(a, b, c.policy);
    if (common == "" || width(common) == 0) {
        if (c.policy && width(a) > 0 && width(b) > 0) { return report(m, id, "No lossless common type"); }
        return report(m, id, "Expected equal numeric types after conversion");
    }
    if (op == "<" || op == ">" || op == ">=" || op == "<=" || op == "==" || op == "!=") { return "Bool"; }
    if ((op == "%" || op == "&" || op == "|" || op == "^" || op == "<<" || op == ">>") && !integerType(common)) {
        return report(m, id, "Expected integer operands");
    }
    return common;
}

@private func assign(c: Context, id: Int) -> String {
    let m = c.model;
    let target = child(m, id, "target");
    let index = localIndex(c, spelling(m, target));
    let value = child(m, id, "value");
    if (index < 0) {
        let kind = kindOf(m, target);
        if (kind != "MemberExpr" && kind != "IndexExpr" && kind != "UnaryExpr") {
            return report(m, target, "Invalid assignment");
        }
        let type = infer(c, target, "");
        expect(c, value, type, "Invalid assignment");
        return type;
    }
    let old = localAt(c.locals, index);
    if (old.constant) { return report(m, target, "Invalid assignment"); }
    if (scalar(m, id, "op") != "=" && !old.initialized) {
        return report(m, target, "possibly uninitialized variable: " + old.name);
    }
    let type = old.type;
    if (hasHole(type)) { type = expect(c, value, type, "Cannot infer type"); }
    else if (c.policy && scalar(m, child(m, old.id, "type"), "name") == "_") {
        let incoming = infer(c, value, "");
        type = commonType(type, incoming, true);
        if (type == "") { return report(m, target, "Cannot infer type: " + old.name); }
    }
    else { expect(c, value, type, "Invalid assignment"); }
    c.locals.set(index, Local(old.id, old.name, type, true, false));
    m.targets.put(target, old.id);
    m.types.put(old.id, type);
    return type;
}

@private func member(c: Context, id: Int, expected: String) -> String {
    let m = c.model;
    let name = spelling(m, id);
    if (name != "") {
        let ds = lookupName(c, name);
        if (ds.size() > 0) { return variable(c, id, name, expected); }
    }
    let object = infer(c, child(m, id, "object"), "");
    if (startsWith(object, "type:")) { object = view(object).subview(5, len(object)).toString(); }
    let field = scalar(m, child(m, id, "member"), "name");
    if (startsWith(object, "Const(")) {
        let nestedTypes = typeArgs(object);
        object = nestedTypes.getOr(0, "");
    }
    let ds = lookupName(c, baseType(object));
    for (let i = 0; i < ds.size(); i++) {
        let d = declAt(ds, i);
        if (kindOf(m, d.id) == "EnumDecl") {
            for (let j = 0; child(m, d.id, "variants", j) > 0; j++) {
                let item = child(m, d.id, "variants", j);
                if (declName(m, item) == field) { m.targets.put(id, item); return object; }
            }
        }
        let fields = fieldsOf(m, d.id);
        for (let j = 0; j < fields.size(); j++) {
            let item = fields.getOr(j, 0);
            if (declName(m, item) == field) {
                m.targets.put(id, item);
                let vars = makeSubstitutions();
                let args = typeArgs(object);
                for (let k = 0; k < args.size(); k++) {
                    let key = scalar(m, child(m, d.id, "parameters", k), "name");
                    vars.put(key, args.getOr(k, ""));
                }
                return typeOfSyntax(contextFor(m, d, vars, "", c.depth), child(m, item, "type"));
            }
        }
    }
    return report(m, id, "Unknown member: " + field);
}

@private func expression(c: Context, id: Int, expected: String) -> String {
    let m = c.model;
    let k = kindOf(m, id);
    if (isLiteral(m, id)) {
        if (literalFits(m, id, expected)) { return expected; }
        if (literalFits(m, id, "Int")) { return "Int"; }
        if (literalFits(m, id, "Int64")) { return "Int64"; }
        return "UInt64";
    }
    if (k == "BoolLiteral") { return "Bool"; }
    if (k == "StringLiteral") { return "String"; }
    if (k == "FloatLiteral") {
        if (expected == "Float32") { return expected; }
        return "Float";
    }
    if (k == "NullLiteral") { return "null"; }
    if (k == "Identifier") { return variable(c, id, scalar(m, id, "name"), expected); }
    if (k == "MemberExpr") { return member(c, id, expected); }
    if (k == "CallExpr") { return call(c, id, expected); }
    if (k == "BinaryExpr") { return binary(c, id); }
    if (k == "AssignExpr") { return assign(c, id); }
    if (k == "CastExpr") {
        infer(c, child(m, id, "value"), "");
        return typeOfSyntax(c, child(m, id, "type"));
    }
    if (k == "UnaryExpr" || k == "PostfixExpr") {
        let op = scalar(m, id, "op");
        let type = infer(c, child(m, id, "operand"), "");
        if (op == "&") { return "Ptr(" + type + ")"; }
        if (op == "*" && startsWith(type, "Ptr(")) {
            let parts = typeArgs(type);
            return parts.getOr(0, "");
        }
        if (op == "!" && type == "Bool") { return type; }
        if (op != "!" && op != "*" && width(type) > 0) { return type; }
        return report(m, id, "Invalid unary operand");
    }
    if (k == "IndexExpr") {
        let type = infer(c, child(m, id, "object"), "");
        expect(c, child(m, id, "indices"), "Int", "Expected integer index");
        if (type == "String") { return "UInt8"; }
        if (startsWith(type, "Array(") || startsWith(type, "Ptr(")) {
            let parts = typeArgs(type);
            return parts.getOr(0, "");
        }
        return report(m, id, "Expected array or pointer");
    }
    if (k == "ListNode") {
        let parts = typeArgs(expected);
        let element = parts.getOr(0, "");
        let count = 0;
        while (child(m, id, "items", count) != 0) {
            let actual = expect(c, child(m, id, "items", count), element, "Array element mismatch");
            if (element == "" || element == "_") { element = actual; }
            count++;
        }
        if (element == "") { return report(m, id, "Cannot infer array element type"); }
        return "Array(" + element + "," + toString(count) + ")";
    }
    if (k == "IfExpr") {
        expect(c, child(m, id, "condition"), "Bool", "Expected Bool");
        let a = infer(c, child(m, id, "thenValue"), expected);
        let b = infer(c, child(m, id, "elseValue"), expected);
        let type = commonType(a, b, c.policy);
        if (type == "") { return report(m, id, "Incompatible branch types"); }
        return type;
    }
    if (k == "LambdaExpr") {
        let inner = nested(c);
        let types = typeArgs(expected);
        let fn = "Fn(";
        let i = 0;
        while (child(m, id, "parameters", i) > 0) {
            let p = child(m, id, "parameters", i);
            let type = typeOfSyntax(c, child(m, p, "type"));
            if (type == "_") { type = types.getOr(i, ""); }
            if (type == "") { return report(m, p, "Cannot infer lambda parameter"); }
            inner.locals.push(Local(p, declName(m, p), type, true, false));
            fn = fn + type + ",";
            i++;
        }
        let requested = types.getOr(i, "");
        if (startsWith(requested, "$")) { requested = ""; }
        let result = expect(inner, child(m, id, "body"), requested, "Return type mismatch");
        return fn + result + ")";
    }
    return report(m, id, "Unsupported expression: " + k);
}

func infer(c: Context, id: Int, expected: String) -> String {
    if (c.model.errors.size() > 0 || id == 0) { return ""; }
    let type = expression(c, id, expected);
    if (type != "") { c.model.types.put(id, type); }
    return type;
}

@private func nested(c: Context) -> Context {
    return Context(c.model, c.file, c.space, c.locals.clone(), c.substitutions, c.result, c.policy, c.depth, c.loops);
}

// Merge parameter evidence across uses of a local callback. Its result
// remains inferred from its body unless it is returned directly.
@private func mergeHint(a: String, b: String) -> String {
    if (a == "" || a == b) { return b; }
    if (b == "") { return a; }
    if (!startsWith(a, "Fn(") || !startsWith(b, "Fn(")) { return ""; }
    let x = typeArgs(a);
    let y = typeArgs(b);
    if (x.size() != y.size()) { return ""; }
    let result = "Fn(";
    for (let i = 0; i < x.size(); i++) {
        let t = commonType(x.getOr(i, ""), y.getOr(i, ""), true);
        if (t == "") { return ""; }
        if (i > 0) { result = result + ","; }
        result = result + t;
    }
    return result + ")";
}

@private func returnHint(c: Context, id: Int, aliases: CheckedBodies, result: String) -> String {
    let m = c.model;
    let k = kindOf(m, id);
    if (k == "Block") {
        // Do not propagate through declarations that could shadow a name.
        let n = astNode(m.tree, id);
        if (n.count != 1) { return ""; }
        let item = astAt(m.tree, id, 0);
        return returnHint(c, item.child, aliases, result);
    }
    if (k == "IfStmt") {
        let a = returnHint(c, child(m, id, "thenBranch"), aliases, result);
        let b = returnHint(c, child(m, id, "elseBranch"), aliases, result);
        return mergeHint(a, b);
    }
    if (k == "ReturnStmt") { return returnHint(c, child(m, id, "value"), aliases, result); }
    if (k == "Identifier" && aliases.contains(spelling(m, id))) { return result; }
    if (k == "BinaryExpr") {
        let a = returnHint(c, child(m, id, "left"), aliases, "_");
        let b = returnHint(c, child(m, id, "right"), aliases, "_");
        return mergeHint(a, b);
    }
    if (k != "CallExpr" || !aliases.contains(spelling(m, child(m, id, "callee")))) { return ""; }
    let fn = "Fn(";
    for (let j = 0; child(m, id, "arguments", j) > 0; j++) {
        let arg = infer(c, child(m, id, "arguments", j), "");
        if (arg == "" || hasHole(arg) || m.errors.size() > 0) { return ""; }
        fn = fn + arg + ",";
    }
    return fn + result + ")";
}

// Only consult later uses when ordinary initializer inference failed. Probe
// in a separate model so later names cannot enter the initializer's scope.
@private func localHint(c: Context, blockId: Int, index: Int, name: String) -> String {
    let trial = probe(c);
    let m = trial.model;
    let aliases = makeCheckedBodies();
    aliases.add(name);
    let n = astNode(m.tree, blockId);
    for (let i = index + 1; i < n.count; i++) {
        let item = astAt(m.tree, blockId, i);
        let id = item.child;
        let k = kindOf(m, id);
        if (k == "VarDecl" || k == "ConstDecl") {
            let value = child(m, id, "initializer");
            let type = typeOfSyntax(trial, child(m, id, "type"));
            if (aliases.contains(spelling(m, value))) {
                if (type != "" && !hasHole(type)) { return type; }
                aliases.add(declName(m, id));
            } else {
                if (type == "" && value > 0) { type = infer(trial, value, ""); }
                trial.locals.push(Local(id, declName(m, id), type, value > 0, k == "ConstDecl"));
            }
        }
        if (k == "ExprStmt") {
            let expr = child(m, id, "expression");
            if (kindOf(m, expr) == "AssignExpr") { assign(trial, expr); }
        }
        if (k == "ReturnStmt" || k == "IfStmt") {
            let hint = returnHint(trial, id, aliases, c.result);
            if (hint != "" || k == "ReturnStmt") { return hint; }
        }
    }
    return "";
}

@private func declareLocal(c: Context, id: Int, start: Int, blockId: Int = 0, index: Int = 0) -> Void {
    let m = c.model;
    let name = declName(m, id);
    let value = child(m, id, "initializer");
    if (localIndex(c, name) >= start) { report(m, id, "Duplicate variable: " + name); return; }
    let type = typeOfSyntax(c, child(m, id, "type"));
    if (value > 0) {
        let target = type;
        let kind = kindOf(m, value);
        let qualifiedConst = startsWith(type, "Const(") && hasHole(type);
        if (qualifiedConst) {
            let parts = typeArgs(type);
            target = parts.getOr(0, "");
        }
        // A later use cannot supply missing evidence for the input
        // parameters of callbacks inside an earlier generic call.
        let callback = false;
        if (kind == "CallExpr") {
            for (let j = 0; child(m, value, "arguments", j) > 0; j++) {
                let arg = child(m, value, "arguments", j);
                if (kindOf(m, arg) == "NamedArg") { arg = child(m, arg, "value"); }
                if (kindOf(m, arg) == "LambdaExpr") { callback = true; }
            }
        }
        if (!callback && !qualifiedConst && blockId > 0 && c.policy && (type == "" || hasHole(type)) && (kind == "CallExpr" || kind == "LambdaExpr")) {
            let trial = probe(c);
            let initial = infer(trial, value, type);
            if (initial == "" || hasHole(initial) || trial.model.errors.size() > 0) {
                let hint = localHint(c, blockId, index, name);
                if (hint != "" && (type == "" || unify(type, hint, makeSubstitutions()))) { target = hint; }
            }
        }
        let inferred = expect(c, value, target, "Initializer mismatch");
        if (qualifiedConst) { type = "Const(" + inferred + ")"; }
        else if (type == "" || hasHole(type)) { type = inferred; }
    }
    if (type == "" || type == "Void") { report(m, id, "Cannot infer type: " + name); return; }
    m.types.put(id, type);
    c.locals.push(Local(id, name, type, value > 0, kindOf(m, id) == "ConstDecl"));
}

// Only paths which reach the join contribute to definite initialization.
// Cloned local vectors keep shadowing and branch-local declarations isolated.
@private func join(c: Context, a: Context, b: Context, leftReturns: Bool, rightReturns: Bool) -> Void {
    for (let i = 0; i < c.locals.size(); i++) {
        let old = localAt(c.locals, i);
        let x = localAt(a.locals, i);
        let y = localAt(b.locals, i);
        let type = old.type;
        if (hasHole(type) || (c.policy && scalar(c.model, child(c.model, old.id, "type"), "name") == "_")) {
            type = x.type;
            if (type == "_") { type = y.type; }
            else if (y.type != "_") { type = commonType(type, y.type, c.policy); }
            if (type == "") { report(c.model, old.id, "Cannot infer type: " + old.name); return; }
            c.model.types.put(old.id, type);
        }
        let ready = (leftReturns || x.initialized) && (rightReturns || y.initialized);
        c.locals.set(i, Local(old.id, old.name, type, ready, old.constant));
    }
}

@private func loopBody(c: Context) -> Context {
    return Context(c.model, c.file, c.space, c.locals.clone(), c.substitutions, c.result, c.policy, c.depth, c.loops + 1);
}

@private func statement(c: Context, id: Int, start: Int) -> Bool {
    let m = c.model;
    let k = kindOf(m, id);
    if (k == "ReturnStmt") {
        let value = child(m, id, "value");
        if (value == 0) {
            if (c.result != "Void") { report(m, id, "Return type mismatch"); }
        } else { expect(c, value, c.result, "Return type mismatch"); }
        return true;
    }
    if (k == "VarDecl" || k == "ConstDecl") { declareLocal(c, id, start); return false; }
    if (k == "ExprStmt") { infer(c, child(m, id, "expression"), ""); return false; }
    if (k == "Block") {
        let inner = nested(c);
        let exits = block(inner, id, inner.locals.size());
        join(c, inner, inner, false, false);
        return exits;
    }
    if (k == "BreakStmt" || k == "ContinueStmt") {
        if (c.loops == 0) { report(m, id, "Loop control outside loop"); }
        return false;
    }
    if (k == "MatchStmt") {
        let subject = child(m, id, "subject");
        expect(c, subject, "Bool", "Expected Bool");
        let yes = 0;
        let no = 0;
        for (let i = 0; child(m, id, "arms", i) > 0; i++) {
            let arm = child(m, id, "arms", i);
            let pattern = child(m, arm, "pattern");
            if (kindOf(m, pattern) != "BoolLiteral") { report(m, pattern, "Expected Boolean pattern"); return false; }
            let v = astGet(m.tree, pattern, "value");
            if ((v.number == 0 && no > 0) || (v.number != 0 && yes > 0)) {
                report(m, id, "Duplicate match pattern");
                return false;
            }
            if (v.number == 0) { no = child(m, arm, "body"); }
            else { yes = child(m, arm, "body"); }
        }
        if (no == 0 || yes == 0) { report(m, id, "Non-exhaustive match"); return false; }
        let a = nested(c);
        let b = nested(c);
        let left = block(a, yes, a.locals.size());
        let right = block(b, no, b.locals.size());
        join(c, a, b, left, right);
        return left && right;
    }
    if (k == "ForStmt") {
        let loop = nested(c);
        statement(loop, child(m, id, "init"), loop.locals.size());
        expect(loop, child(m, id, "condition"), "Bool", "Expected Bool");
        let body = loopBody(loop);
        block(body, child(m, id, "body"), body.locals.size());
        infer(body, child(m, id, "step"), "");
        join(c, loop, body, false, false);
        return false;
    }
    if (k == "IfStmt" || k == "WhileStmt") {
        expect(c, child(m, id, "condition"), "Bool", "Expected Bool");
        let a = nested(c);
        let b = nested(c);
        if (k == "WhileStmt") {
            a = loopBody(c);
            block(a, child(m, id, "body"), a.locals.size());
            join(c, a, b, false, false);
            return false;
        }
        let left = statement(a, child(m, id, "thenBranch"), a.locals.size());
        let other = child(m, id, "elseBranch");
        let right = other > 0 && statement(b, other, b.locals.size());
        join(c, a, b, left, right);
        return left && right;
    }
    report(m, id, "Unsupported statement: " + k);
    return false;
}

@private func block(c: Context, id: Int, start: Int) -> Bool {
    let m = c.model;
    let n = astNode(m.tree, id);
    let returned = false;
    let current = c;
    for (let i = 0; i < n.count && m.errors.size() == 0; i++) {
        let item = astAt(m.tree, id, i);
        if (kindOf(m, item.child) == "ImportDecl" && scalar(m, item.child, "path") == "inference") {
            current = Context(m, c.file, c.space, c.locals, c.substitutions, c.result, true, c.depth, c.loops);
            continue;
        }
        if (kindOf(m, item.child) == "VarDecl" || kindOf(m, item.child) == "ConstDecl") {
            declareLocal(current, item.child, start, id, i);
            continue;
        }
        if (statement(current, item.child, start)) { returned = true; }
    }
    for (let i = start; i < c.locals.size(); i++) {
        let v = localAt(c.locals, i);
        if (hasHole(v.type)) { report(m, v.id, "Cannot infer type: " + v.name); }
    }
    return returned;
}

func checkFunction(m: SemanticModel, s: Signature, vars: Substitutions, depth: Int) -> Void {
    let id = s.decl.id;
    let body = child(m, id, "body");
    let key = toString(id) + ":" + functionType(s, vars);
    if (!m.checked.add(key)) { return; }
    if (depth > 64) { report(m, id, "Generic instantiation depth exceeded"); return; }
    let result = substitute(s.result, vars);
    let c = contextFor(m, s.decl, parameterTypes(s, vars), result, depth);
    for (let i = 0; i < s.params.size(); i++) {
        let param = s.params.getOr(i, 0);
        let name = declName(m, param);
        if (localIndex(c, name) >= 0) { report(m, param, "Duplicate variable: " + name); return; }
        let type = substitute(s.types.getOr(i, ""), vars);
        let value = child(m, param, "defaultValue");
        if (value != 0) { expect(c, value, type, "Initializer mismatch"); }
        c.locals.push(Local(param, name, type, true, false));
        m.types.put(param, type);
    }
    if (body > 0 && !block(c, body, 0) && result != "Void") { report(m, id, "missing return in " + s.decl.name); }
}

func analyze(m: SemanticModel) -> String {
    validateDeclarations(m);
    for (let pass = 0; pass < 2; pass++) {
        for (let i = 0; i < m.declarations.size() && m.errors.size() == 0; i++) {
            let d = declAt(m.declarations, i);
            let k = kindOf(m, d.id);
            if (k == "FunctionDecl") {
                if (pass == 1) {
                    let s = signature(m, d);
                    if (s.variables.size() == 0) { checkFunction(m, s, makeSubstitutions(), 0); }
                }
            } else if (pass == 0) {
                let c = contextFor(m, d, makeSubstitutions(), "", 0);
                if (k == "GenericStructDecl") { signature(m, d); }
                else if (k == "ConstDecl") { declareLocal(c, d.id, 0); }
                else if (k == "StructDecl" || k == "UnionDecl") {
                    let fields = fieldsOf(m, d.id);
                    for (let j = 0; j < fields.size(); j++) { declareLocal(c, fields.getOr(j, 0), 0); }
                } else if (k != "EnumDecl" && k != "NamespaceDecl") {
                    report(m, d.id, "Unsupported file declaration: " + k);
                }
            }
        }
    }
    return m.errors.getOr(0, "");
}
