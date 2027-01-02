import compiler.translater.typed.Builders;
import compiler.translater.declarations.Layout;
import compiler.translater.declarations.RuleEval;
import compiler.translater.declarations.Reflection;
import compiler.ast.Catalog;
import compiler.typesystem.constraints.Constraints;
import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.translater.ownership.Check;
import compiler.typesystem.types.Types;
import std.strings;

// A later use can fill a local result hole, but cannot select a bare
// overload or supply missing evidence for callbacks inside an earlier call.
@private func acceptsHint(s: Scope, decl: Int) -> Bool {
    let a = s.analysis;
    let t = a.tree;
    let init = childOf(t, decl, "initializer");
    if (init == 0) { return false; }
    let kind = kindOf(t, init);
    if (kind == "Identifier") { return a.bindings.getOr(init, 0) != 0; }
    if (kind != "CallExpr") { return kind == "LambdaExpr"; }
    let node = astNode(t, init);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, init, i);
        if (item.field != "arguments") { continue; }
        let arg = item.child;
        if (kindOf(t, arg) == "NamedArg") { arg = childOf(t, arg, "value"); }
        if (kindOf(t, arg) == "LambdaExpr") { return false; }
    }
    return true;
}

@private func identifier(s: Scope, id: Int, read: Bool, expected: String = "") -> String {
    let a = s.analysis;
    let name = textOf(a.tree, id, "name");
    let receiver = s.locals.getOr(0, 0);
    if ((name == "self" || name == "super") && kindOf(a.tree, receiver) == "OOClassDecl") {
        a.bindings.put(id, receiver);
        if (name == "self") { return declName(a.tree, receiver); }
        let parent = parentOf(a, receiver);
        if (parent == 0) { return reject(s, id, "No superclass: " + declName(a.tree, receiver)); }
        return declName(a.tree, parent);
    }
    let decl = localId(s, name, 0);
    let captured = a.names.captures.getOr(id, 0);
    if (captured != 0 && decl != captured) {
        let active = false;
        for (let i = 0; i < s.locals.size(); i++) {
            if (s.locals.getOr(i, 0) == captured) { active = true; break; }
        }
        if (!active) { return reject(s, id, "out of scope syntax capture: " + name); }
        decl = captured;
    }
    if (decl == 0) {
        for (let i = 0; i < a.constants.size(); i++) {
            let constant = a.constants.getOr(i, 0);
            if (visibleDecl(s, constant) && declName(a.tree, constant) == name) {
                if (decl != 0) { return reject(s, id, "Ambiguous constant: " + name); }
                decl = constant;
            }
        }
        if (decl == 0 && read && (typeOperand(s, id) != "" || builtinDomain(name))) { return "Type"; }
        if (decl == 0 && read) { return functionReference(s, id, name, expected); }
        if (decl == 0) { return reject(s, id, "Unbound variable: " + name); }
        a.bindings.put(id, decl);
        let ty = substitute(s, a.types.getOr(decl, ""));
        if (ty == "") { return reject(s, id, "Unresolved constant: " + name); }
        return ty;
    }
    a.bindings.put(id, decl);
    if (s.checking && read && !s.assigned.contains(decl)) {
        return reject(s, id, "possibly uninitialized variable: " + name);
    }
    let ty = substitute(s, a.types.getOr(decl, ""));
    if (read && s.inference && !s.checking && ty == "" && expected != "" && expected != "_"
        && acceptsHint(s, decl) && !s.hints.contains(decl)) {
        s.hints.put(decl, expected);
    }
    return ty;
}

@private func fieldType(s: Scope, id: Int, owner: String, name: String) -> String {
    let a = s.analysis;
    let t = a.tree;
    if (name == "length" && arrayElement(owner) != "" && metadataType(s, owner, makeAssigned())) { return "Int"; }
    if (owner == "$IRFunction" && name == "result") { return "Type"; }
    if (owner == "$IRFunction" && name == "parameterCount") { return "Int"; }
    if (owner == "$IRCall" && name == "argumentCount") { return "Int"; }
    if (owner == "IRNode") {
        let property = irProperty(owner, name);
        if (property != "" || id == 0) { return property; }
        return reject(s, id, "Unknown IRNode property: " + name);
    }
    if (owner == "Fields" && name == "length") { return "Int"; }
    if (owner == "Field") {
        if (name == "name") { return "String"; }
        if (name == "type") { return "Type"; }
        if (name == "writable") { return "Bool"; }
        if (name == "offset") { return "Int"; }
    }
    if (id != 0 && owner == "Field") { return reject(s, id, "Unknown field property: " + name); }
    if (id != 0 && owner == "Fields") { return reject(s, id, "Unknown field list property: " + name); }
    let record = loadedRecord(s, owner);
    if (objectKind(kindOf(t, record))) {
        if (id == 0) { return ""; }
        let field = objectMember(a, record, name);
        if (kindOf(t, field) != "VarDecl") { return reject(s, id, "Unknown field " + owner + "." + name); }
        a.bindings.put(id, field);
        return annotation(t, field, "type");
    }
    let layout = layoutForType(s, id, owner);
    let body = layout.body;
    let node = astNode(t, body);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, body, i);
        if (declName(t, item.child) == name) {
            if (id != 0) { a.bindings.put(id, item.child); }
            return recordField(t, layout, item.child);
        }
    }
    if (id == 0) { return ""; }
    return reject(s, id, "Unknown field " + owner + "." + name);
}

// Both a constraint probe and an actual expression require the same
// non-generic binary signature. An imported tie is ambiguous.
@private func binaryResult(s: Scope, id: Int, op: String, x: String, y: String) -> String {
    if (pointerBase(x) != "" && pointerBase(x) != "Void") {
        if (op == "-" && x == y) { return "Int64"; }
        if ((op == "+" || op == "-") && y == "Int") { return x; }
    }
    if (op == "+" && x == "Int" && pointerBase(y) != "" && pointerBase(y) != "Void") { return y; }
    if (x == y && (op == "==" || op == "!=") && kindOf(s.analysis.tree, recordFor(s, x)) == "EnumDecl") { return "Bool"; }
    let builtin = binaryType(op, x, y, s.inference && id != 0);
    if (builtin != "") { return builtin; }
    if (x == y && familyName(x) == "CFn" && (op == "==" || op == "!=")) { return "Bool"; }
    if (x == y && (x == "String" || pointerBase(x) != "") &&
        (op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=")) { return "Bool"; }
    return operatorResult(s, id, op, x, y);
}

@private func operatorResult(s: Scope, id: Int, op: String, x: String, y: String) -> String {
    let a = s.analysis;
    let t = a.tree;
    let selected = 0;
    let tied = false;
    let operators = namedFunctions(a, op);
    for (let i = 0; i < operators.size(); i++) {
        let fn = operators.getOr(i, 0);
        if (clonedFunction(a, fn)) { continue; }
        if (declName(t, fn) != op || !visibleDecl(s, fn) || hasModifier(t, fn, "comptime")) { continue; }
        let params = parameters(t, fn);
        let arity = 2;
        if (y == "") { arity = 1; }
        if (params.size() != arity || annotation(t, params.getOr(0, 0), "type") != x ||
            (arity == 2 && annotation(t, params.getOr(1, 0), "type") != y)) { continue; }
        if (selected != 0 && fileOf(t, selected) == s.unit && fileOf(t, fn) != s.unit) { continue; }
        tied = selected != 0 && (fileOf(t, selected) == s.unit) == (fileOf(t, fn) == s.unit);
        selected = fn;
    }
    if (selected == 0 || tied) { return ""; }
    if (id != 0) { a.bindings.put(id, selected); }
    return annotation(t, selected, "result");
}

@private func capability(s: Scope, ty: String, id: Int, kind: String, name: String) -> String {
    if (kind == "Operator") { return binaryResult(s, 0, name, ty, ty); }
    if (kind == "Member") { return fieldType(s, 0, ty, name); }
    if (kind == "Implements") {
        let target = recordFor(s, name);
        if (kindOf(s.analysis.tree, target) == "OOInterfaceDecl" && projectsTo(s.analysis, recordFor(s, ty), target)) { return "true"; }
        return "false";
    }
    if (kind == "Method") {
        let signature = astGet(s.analysis.tree, id, "arguments", 1);
        let expected = typeSyntax(s.analysis.tree, signature.child);
        let actual = methodSignature(s, ty, name);
        if (actual != "" && (expected == "" || actual == expected)) { return "true"; }
        return "false";
    }
    let rule = s.analysis.rules.getOr(id, ReflectedRule("", 0));
    if (kind == "Singleton") {
        if (rule.kind == "domain") {
            if (domainAccepts(s, id, rule.fn, ty)) { return "true"; }
            return "false";
        }
        if (rule.kind != "singleton") { return ""; }
        if (loadedRecord(s, ty) == rule.fn) { return "true"; }
        return "false";
    }
    if (rule.kind == "facts" && matchesFacts(s.analysis.tree, rule.fn, ty)) { return "true"; }
    if (rule.kind == "body" && runRule(s, id, rule.fn, ty,
        (child: Int, receiver: String) => testRule(s, child, receiver))) { return "true"; }
    return "false";
}

@private func testRule(s: Scope, child: Int, ty: String) -> Bool {
    let result = evaluateRule(s.analysis.tree, child, ty,
        (id: Int, kind: String, name: String) => capability(s, ty, id, kind, name));
    return result.matches;
}

@private func testConstraint(s: Scope, p: Int, ty: String) -> Predicate {
    return evaluatePredicate(s.analysis.tree, p, ty,
        (id: Int, kind: String, name: String) => capability(s, ty, id, kind, name));
}

// Walk resolved uses, including nested lambdas. Only declarations visible
// before this lambda's parameters can require slots in its environment.
@private func collectCaptures(s: Scope, id: Int, outer: Assigned, seen: Assigned, slots: Symbols) -> Void {
    let a = s.analysis;
    let node = astNode(a.tree, id);
    if (node.kind == "Identifier") {
        let decl = a.bindings.getOr(id, 0);
        if (outer.contains(decl) && !seen.contains(decl)) {
            if (sliceElement(a.types.getOr(decl, "")) != "") { reject(s, id, "Cannot capture a borrowed slice"); }
            seen.add(decl);
            slots.push(decl);
        }
        return;
    }
    let op = textOf(a.tree, id, "op");
    if (node.kind == "AssignExpr" || op == "++" || op == "--") {
        let target = childOf(a.tree, id, "target");
        if (node.kind != "AssignExpr") { target = childOf(a.tree, id, "operand"); }
        if (outer.contains(a.bindings.getOr(target, 0))) { reject(s, target, "Invalid assignment to capture"); }
    }
    for (let i = 0; i < node.count; i++) {
        let item = astAt(a.tree, id, i);
        if (item.child != 0) { collectCaptures(s, item.child, outer, seen, slots); }
    }
}

@private func lambdaType(s: Scope, id: Int, expected: String) -> String {
    let t = s.analysis.tree;
    let params = parameters(t, id);
    let target = expected;
    // A template argument can already carry a contextual Fn signature.
    // Preserve it, as well as C pointers chosen by an earlier visit.
    if (target == "" && fnParts(s.analysis.types.getOr(id, "")).size() > 0) {
        target = s.analysis.types.getOr(id, "");
    }
    let context = fnParts(target);
    if (context.size() == 0 && !s.inference) {
        return reject(s, id, "Specify Fn type or import inference");
    }
    if (context.size() > 0 && context.size() != params.size() + 1) {
        return reject(s, id, "Lambda parameter count mismatch");
    }
    let parts = makeTypeParts();
    let inner = Scope(s.analysis, s.unit, s.visible, s.locals.clone(), s.assigned.clone(),
                      "", s.inference, s.checking, loopPaths(false), s.arguments, s.hints);
    let start = s.locals.size();
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        let ty = substitute(s, signatureType(s.analysis, param, "type"));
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
    if (sliceElement(actual) != "") { return reject(s, body, "Cannot return a borrowed slice"); }
    if (result == "" || mentions(result, "_")) { result = actual; }
    else { requireType(inner, body, actual, result, "Lambda result type mismatch"); }
    if (s.checking) {
        let outer = makeAssigned();
        for (let i = 0; i < start; i++) { outer.add(s.locals.getOr(i, 0)); }
        let slots = makeSymbols();
        collectCaptures(s, body, outer, makeAssigned(), slots);
        if (familyName(target) == "CFn" && slots.size() != 0) {
            return reject(s, id, "C function pointer cannot capture local variables");
        }
        s.analysis.captures.put(id, slots);
    }
    parts.push(result);
    if (familyName(target) == "CFn") { return appliedName(parts, "CFn"); }
    return appliedName(parts, "Fn");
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
@private func tryArgument(s: Scope, id: Int, expected: String) -> String {
    let a = s.analysis;
    let trial = Analysis(a.cells, makeCaptureLayouts(), a.meta, a.names, a.rules, makeInstances(), makeNodeRefs(), a.imports, a.policies, a.tree, a.types.clone(),
                         a.bindings.clone(), a.functions, a.records, a.layouts, a.constants, makeIssues(), a.clones, a.owners, a.providers, a.lives, makeRevisions(), a.templates);
    let probe = Scope(trial, s.unit, s.visible, s.locals.clone(), s.assigned.clone(), s.result, s.inference, true, s.loops, s.arguments, s.hints.clone());
    let ty = inferExpected(probe, id, expected);
    if (trial.issues.size() > 0) { return ""; }
    return ty;
}

// Keep diagnostics local until a nested call has a contextual result type.
// Preserve source-order effects and surface errors unrelated to overloads.
@private func inferArgument(s: Scope, arg: Int) -> Void {
    let a = s.analysis;
    let kind = kindOf(a.tree, arg);
    if (kind == "LambdaExpr" || kind == "NullLiteral") { return; }
    if (kind != "CallExpr" || !s.inference) { inferExpr(s, arg); return; }
    let nested = Analysis(a.cells, a.captures, a.meta, a.names, a.rules, a.instances, a.calls, a.imports, a.policies, a.tree, a.types,
                          a.bindings, a.functions, a.records, a.layouts, a.constants, makeIssues(), a.clones, a.owners, a.providers, a.lives, a.revisions, a.templates);
    let inner = Scope(nested, s.unit, s.visible, s.locals, s.assigned, s.result,
                      s.inference, s.checking, s.loops, s.arguments, s.hints);
    let ty = inferExpr(inner, arg);
    if (nested.issues.size() > 0) {
        let issue = nested.issues.getOr(0, Issue(0, ""));
        if (ty != "" || !startsWith(issue.message, "No matching overload: ")) {
            if (a.issues.size() == 0) {
                for (let i = 0; i < nested.issues.size(); i++) {
                    a.issues.push(nested.issues.getOr(i, issue));
                }
            }
        }
    }
}

@private func pendingCall(a: Analysis, arg: Int) -> Bool {
    return kindOf(a.tree, arg) == "CallExpr" && a.types.getOr(arg, "") == "";
}

// Explicit lambda parameters constrain siblings before the body is typable.
// An identity body can also propagate its required result back to its input.
@private func callbackEvidence(s: Scope, arg: Int, pattern: String, bound: TypeArgs) -> Bool {
    let t = s.analysis.tree;
    let parts = fnParts(pattern);
    let params = parameters(t, arg);
    if (parts.size() != params.size() + 1) { return true; }
    let body = childOf(t, arg, "body");
    for (let i = 0; i < params.size(); i++) {
        let p = params.getOr(i, 0);
        let ty = substitute(s, annotation(t, p, "type"));
        let input = parts.getOr(i, "");
        if (ty == "_" && kindOf(t, body) == "Identifier" && textOf(t, body, "name") == declName(t, p)
            && bound.contains(input) && bound.getOr(input, "") == "") {
            ty = callbackHint(bound, parts.getOr(params.size(), ""));
        }
        if (ty != "" && !mentions(ty, "_") && !matchShape(bound, input, ty)) { return false; }
    }
    return true;
}

struct Candidate { let score: Int; let result: String; let bound: TypeArgs; }
specialize CandidateMatches = std.Map(Int, Candidate);

// Preserve every distinct lower bound. A pairwise join can introduce Int64
// from Int and UInt32 and then wrongly rule out an exact Float conversion.
@private func commonArgument(s: Scope, params: Symbols, args: Symbols, targets: TypeParts, key: String) -> String {
    if (!s.inference) { return ""; }
    let a = s.analysis;
    let t = a.tree;
    let sources = makePredicates();
    for (let i = 0; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        if (arg == 0 || targets.getOr(i, "") != key || pendingCall(a, arg)) { continue; }
        let kind = kindOf(t, arg);
        if (kind == "IntLiteral" || kind == "LambdaExpr") { continue; }
        sources.add(a.types.getOr(arg, ""));
    }
    if (sources.size() < 2) { return ""; }
    let param = 0;
    for (let i = 0; i < params.size(); i++) {
        let p = params.getOr(i, 0);
        if (declName(t, p) == key) { param = p; break; }
    }
    let candidates = ["Int8", "UInt8", "Int16", "UInt16", "Int", "UInt32", "Int64", "UInt64", "Float32", "Float"];
    let best = "";
    let minimum = 100000;
    for (let i = 0; i < len(candidates); i++) {
        let target = candidates[i];
        let score = 0;
        for (let j = 0; j < sources.size(); j++) {
            let cost = conversion(sources.getOr(j, ""), target, true);
            if (cost < 0) { score = -1; break; }
            score = score + cost;
        }
        if (score < 0 || score > minimum) { continue; }
        let check = testConstraint(s, param, target);
        if (!check.matches) { continue; }
        if (score == minimum) { best = ""; }
        else { best = target; minimum = score; }
    }
    return best;
}

@private func candidate(s: Scope, fn: Int, args: Symbols, expected: String, unique: Bool, explicit: TypeParts) -> Candidate {
    let a = s.analysis;
    let t = a.tree;
    let params = parameters(t, fn);
    let bound = makeTypeArgs();

    let targets = makeTypeParts();
    let fixed = makeTypeArgs();
    let joinedKeys = makePredicates();
    let defaults = 0;
    let bad = Candidate(-1, "", makeTypeArgs());
    let result = signatureType(a, fn, "result");
    let penalty = 0;
    let prefix = dependentPrefix(a, fn, params);
    if (prefix > 0) {
        let missing = params.size() - args.size();
        if (missing < 0 || missing > prefix) { return bad; }
        // A sole candidate reports exact conflicts at execution. Probe
        // overloads without mutating interpreter locals or emitting errors.
        let binder = params.getOr(0, 0);
        let constrained = kindOf(t, childOf(t, binder, "type")) == "ApplyType";
        if (unique && !constrained) { return Candidate(0, result, bound); }
        let suppliedType = typeOperand(s, args.getOr(0, 0));
        if (suppliedType == "" && missing != prefix) { return bad; }
        if (suppliedType != "" && missing != 0) { return bad; }
        let element = suppliedType;
        let lengths = makeTypeArgs();
        // Known explicit lengths constrain the probe just like array shapes.
        // Leave frame-dependent expressions to the interpreter.
        if (missing == 0) {
            for (let j = 1; j < prefix; j++) {
                let arg = args.getOr(j, 0);
                if (a.types.getOr(arg, "") != "Int") { return bad; }
                let n = constantInt(t, arg, a.bindings, a.types);
                if (n.ok) { lengths.put(declName(t, params.getOr(j, 0)), toString(n.value)); }
            }
        }
        for (let i = prefix; i < params.size(); i++) {
            let arg = args.getOr(i-missing, 0);
            let actual = a.types.getOr(arg, "");
            if (actual == "") { return bad; }
            let pattern = childOf(t, params.getOr(i, 0), "type");
            if (kindOf(t, pattern) == "ArrayType") {
                let shape = arrayShape(actual);
                if (axes(shape).size() != 1 || fixedLength(shape) < 0 || arrayElement(actual) == "") { return bad; }
                let key = textOf(t, childOf(t, pattern, "size"), "name");
                if (lengths.getOr(key, shape) != shape) { return bad; }
                lengths.put(key, shape);
                actual = arrayElement(actual);
            } else { penalty++; }
            if (element != "" && element != actual) { return bad; }
            element = actual;
        }
        if (constrained) {
            let evidence = makeTypeArgs();
            evidence.put(declName(t, binder), element);
            if (!testConstraint(s, binder, element).matches || !guardsMatch(s, params, evidence)) { return bad; }
        }
        return Candidate(penalty, result, bound);
    }
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        let target = signatureType(a, param, "type");
        if (target == "Type" && !a.names.metadata.contains(fn)) {
            let key = declName(t, param);
            let rule = constraintName(t, param);
            let supplied = explicit.getOr(bound.size(), "");
            bound.put(key, supplied);
            if (supplied != "") { fixed.put(key, supplied); }

            if (penalty == 0) { penalty = 2; }
            if (rule != "") { penalty = 1; }
        } else if (targets.size() < args.size()) {
            if (args.getOr(targets.size(), 0) == 0) {
                if (childOf(t, param, "defaultValue") == 0) { return bad; }
                defaults++;
            }
            targets.push(target);
        } else {
            if (childOf(t, param, "defaultValue") == 0) { return bad; }
            defaults++;
        }
    }
    if (childOf(t, fn, "body") == 0 && hasModifier(t, fn, "$variadic")) {
        while (targets.size() < args.size()) {
            let arg = args.getOr(targets.size(), 0);
            let ty = a.types.getOr(arg, "");
            if (!cAbi(ty) && !cSignature(ty) && numericWidth(ty) == 0 && ty != "Bool") { return bad; }
            targets.push(ty);
        }
    }
    if (explicit.size() > bound.size() || targets.size() != args.size()) { return bad; }

    // Fix nested and nonliteral occurrences first. An integer literal can
    // then adopt a narrower type regardless of its argument position.
    if (bound.size() > 0) {
        for (let phase = 0; phase < 3; phase++) {
            for (let i = 0; i < args.size(); i++) {
                let arg = args.getOr(i, 0);
                if (arg == 0 || kindOf(t, arg) == "LambdaExpr") { continue; }
                let pattern = targets.getOr(i, "");
                let ty = a.types.getOr(arg, "");
                if (pendingCall(a, arg)) { continue; }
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
                        if (fixed.contains(pattern) || joinedKeys.contains(pattern) || conversion(ty, previous, s.inference) >= 0) { continue; }
                        let joined = commonArgument(s, params, args, targets, pattern);
                        if (joined == "") { return bad; }
                        bound.put(pattern, joined);
                        joinedKeys.add(pattern);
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
                if (!callbackEvidence(s, arg, pattern, bound)) { return bad; }
                let ty = tryArgument(s, arg, callbackHint(bound, pattern));
                if (ty != "" && !matchShape(bound, pattern, ty)) { return bad; }
            }
            if (sameTypes(prior, bound)) { break; }
        }
        for (let i = 0; i < params.size(); i++) {
            let p = params.getOr(i, 0);
            if (a.names.metadata.contains(fn) || annotation(t, p, "type") != "Type") { continue; }
            let ty = bound.getOr(declName(t, p), "");
            let constraint = testConstraint(s, p, ty);
            if (ty == "" || !constraint.matches) {
                if (unique && fixed.contains(declName(t, p))) { reject(s, fn, "Unsatisfied constraint: " + ty); }
                return bad;
            }
        }
    }
    if (bound.size() > 0 && !guardsMatch(s, params, bound)) { return bad; }
    let cost = 0;
    for (let i = 0; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        if (arg == 0) { continue; }
        let target = applyTypes(bound, targets.getOr(i, ""));
        if (kindOf(t, arg) == "LambdaExpr" ||
            (familyName(target) == "CFn" && kindOf(t, arg) == "Identifier" && localId(s, textOf(t, arg, "name"), 0) == 0)) {
            if (tryArgument(s, arg, target) != target) { return bad; }
            continue;
        }
        let actual = a.types.getOr(arg, "");
        if (kindOf(t, arg) == "NullLiteral") {
            if (pointerBase(target) == "") { return bad; }
            if (unique) { actual = inferExpected(s, arg, target); }
            else { actual = target; }
        } else if (pendingCall(a, arg)) {
            // A unique callee can commit immediately. Replaying its entire
            // argument tree at every level would be exponential for id(id(...)).
            if (unique) { actual = inferExpected(s, arg, target); }
            else { actual = tryArgument(s, arg, target); }
            if (actual == "") { return bad; }
        }
        let rank = argumentCost(s, arg, actual, target);
        if (rank < 0) {
            if (unique && fixed.contains(targets.getOr(i, ""))) {
                reject(s, arg, "Generic argument type mismatch");
            }
            return bad;
        }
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
    let nested = familyName(pattern);
    if (nested == "" || nested == "Fn") { return true; }
    let left = typeParts(pattern);
    let right = typeParts(actual);
    if (nested != familyName(actual) || left.size() != right.size()) {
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
        if (!bindField(s, id, name, bound, annotation(t, field, "type"), actual)) { return ""; }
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
        let arg = values.getOr(item.child, childOf(t, item.child, "initializer"));
        if (arg == 0) { return reject(s, id, "Missing argument: " + key); }
        let target = recordField(t, layout, item.child);
        if (target == "Void") { return reject(s, id, "Void field: " + key); }
        if (!knownType(s, target)) { return reject(s, item.child, "Unknown type: " + target); }
        if (!values.contains(item.child)) { inferExpected(s, arg, target); }
        if (kindOf(t, arg) == "NullLiteral") {
            if (pointerBase(target) == "") { return reject(s, arg, "Argument type mismatch: " + key); }
            noteType(a, arg, target);
        }
        requireType(s, arg, a.types.getOr(arg, ""), target, "Argument type mismatch: " + key);
    }
    a.bindings.put(childOf(t, id, "callee"), family);
    return appliedName(parts, name);
}

// Evaluate in source order, then align named arguments with each overload.
@private func orderedArgs(t: AstTree, fn: Int, args: Symbols, metadata: Bool) -> Symbols {
    let ordered = makeSymbols();
    let params = parameters(t, fn);
    let named = false;
    for (let i = 0; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        if (kindOf(t, arg) == "NamedArg") { named = true; }
        else if (named) { return makeSymbols(); }
        else { ordered.push(arg); }
    }
    if (!named) { return args; }
    let start = ordered.size();
    let index = 0;
    let matched = start;
    for (let i = 0; i < params.size() && matched < args.size(); i++) {
        let p = params.getOr(i, 0);
        if (!metadata && annotation(t, p, "type") == "Type") { continue; }
        index++;
        if (index <= start) { continue; }
        let value = 0;
        for (let j = start; j < args.size(); j++) {
            let arg = args.getOr(j, 0);
            if (textOf(t, arg, "name") == declName(t, p)) { value = childOf(t, arg, "value"); break; }
        }
        // Keep an omitted optional parameter as an empty position. Its
        // default contributes to ranking but cannot supply type evidence.
        if (value != 0) { matched++; }
        else if (childOf(t, p, "defaultValue") == 0) { return makeSymbols(); }
        ordered.push(value);
    }
    if (matched != args.size()) { return makeSymbols(); }
    return ordered;
}

// Infer missing lambda inputs from all calls, including calls in different
// branches. Leave the result open so the lambda body can determine it.
@private func collectInputs(s: Scope, decl: Int, args: Symbols) -> Void {
    let t = s.analysis.tree;
    let init = childOf(t, decl, "initializer");
    let kind = kindOf(t, init);
    if (kind != "LambdaExpr" && kind != "Identifier") { return; }
    if (!acceptsHint(s, decl)) { return; }
    let declared = annotation(t, decl, "type");
    if (declared != "" && !mentions(declared, "_")) { return; }
    let fixed = fnParts(declared);
    let parts = fnParts(s.hints.getOr(decl, declared));
    if (parts.size() == 0) {
        for (let i = 0; i <= args.size(); i++) { parts.push("_"); }
    }
    if (parts.size() != args.size() + 1) { return; }
    for (let i = 0; i < args.size(); i++) {
        if (fixed.getOr(i, "_") != "_") { continue; }
        let actual = s.analysis.types.getOr(args.getOr(i, 0), "");
        if (actual == "") { continue; }
        let old = parts.getOr(i, "_");
        if (old == "_") { old = ""; }
        let joined = commonType(old, actual, true);
        if (joined == "") { return; }
        parts.set(i, joined);
    }
    s.hints.put(decl, appliedName(parts, "Fn"));
}

// Visit values in source order, but bind them to fields by declaration ID.
// A partially specified result supplies context to nested records and lambdas.
@private func constructRecord(s: Scope, id: Int, record: Int, args: Symbols, expected: String) -> String {
    let a = s.analysis;
    let t = a.tree;
    let family = declName(t, record);
    if (familyName(expected) != "" && genericRecord(s, familyName(expected)) == record) { family = familyName(expected); }
    let params = parameters(t, record);
    let hints = typeParts(expected);
    let bound = makeTypeArgs();
    for (let i = 0; i < params.size(); i++) {
        let hint = "_";
        if (familyName(expected) == family) { hint = hints.getOr(i, "_"); }
        bound.put(textOf(t, params.getOr(i, 0), "name"), hint);
    }
    let layout = recordLayout(a, record);
    for (let i = 0; i < layout.args.size(); i++) {
        let key = layout.args.keyOr(i, "");
        bound.put(key, layout.args.getOr(key, ""));
    }
    let body = layout.body;
    let fields = astNode(t, body);
    if (fields.count != args.size()) { return reject(s, id, "Wrong field count: " + family); }
    let used = makeAssigned();
    let named = false;
    for (let i = 0; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        let slot = astAt(t, body, i);
        let field = slot.child;
        if (kindOf(t, arg) == "NamedArg") {
            named = true;
            let label = textOf(t, arg, "name");
            field = 0;
            for (let j = 0; j < fields.count; j++) {
                let item = astAt(t, body, j);
                if (declName(t, item.child) == label) { field = item.child; break; }
            }
            if (field == 0) { return reject(s, arg, "Unknown field: " + label); }
            arg = childOf(t, arg, "value");
        } else if (named) { return reject(s, arg, "Positional argument after named argument"); }
        if (!used.add(field)) { return reject(s, arg, "Duplicate argument: " + declName(t, field)); }
        let pattern = recordField(t, layout, field);
        let target = applyTypes(bound, pattern);
        let actual = inferExpected(s, arg, target);
        if (actual == "") { return ""; }
        if (mentions(target, "_")) {
            if (!matchShape(makeTypeArgs(), target, actual)) { return reject(s, arg, "Partial type mismatch"); }
            let inferred = makeTypeArgs();
            for (let j = 0; j < params.size(); j++) { inferred.put(textOf(t, params.getOr(j, 0), "name"), ""); }
            if (!matchShape(inferred, pattern, actual)) { return reject(s, arg, "Field type mismatch"); }
            for (let j = 0; j < inferred.size(); j++) {
                let key = inferred.keyOr(j, "");
                let ty = inferred.getOr(key, "");
                if (ty != "") { bound.put(key, ty); }
            }
        } else { requireType(s, arg, actual, target, "Field type mismatch"); }
    }
    let parts = makeTypeParts();
    for (let i = 0; i < params.size(); i++) {
        let key = textOf(t, params.getOr(i, 0), "name");
        let ty = bound.getOr(key, "");
        if (!knownType(s, ty) || ty == "Void") { return reject(s, id, "Cannot infer type: " + key); }
        parts.push(ty);
    }
    a.bindings.put(childOf(t, id, "callee"), record);
    return appliedName(parts, family);
}

// Type arguments and comparisons use the same substitutions. A local
// value shadows a type name and must go through ordinary expression lookup.
func typeOperand(s: Scope, id: Int) -> String {
    let t = s.analysis.tree;
    if (kindOf(t, id) != "Identifier") { return ""; }
    let label = textOf(t, id, "name");
    let alias = constantType(s, label);
    if (alias != "") { return alias; }
    if (s.arguments.contains(label) && localId(s, label, 0) != 0) {
        let bound = s.arguments.getOr(label, label);
        if (bound != "" && bound != label) { return bound; }
        return label;
    }
    if (localId(s, label, 0) != 0) { return ""; }
    let ty = substitute(s, canonicalType(label));
    if (!knownType(s, ty)) { return ""; }
    return ty;
}

// Only use a statically known extent for a direct builtin call. A local
// Fields value may have been reassigned since its initializer.
@private func fieldExtent(s: Scope, expr: Int) -> Int {
    let a = s.analysis;
    let t = a.tree;
    let callee = childOf(t, expr, "callee");
    if (kindOf(t, expr) != "CallExpr" || callName(t, callee) != "fields" ||
        a.bindings.contains(callee)) { return -1; }
    let arg = childOf(t, expr, "arguments");
    if (arg == 0) { return 0; }
    let record = recordFor(s, typeOperand(s, arg));
    if (record == 0) { return -1; }
    let layout = recordLayout(a, record);
    let body = astNode(t, layout.body);
    return body.count;
}

@private func catalogCall(s: Scope, id: Int, name: String, args: Symbols) -> String {
    let arity = catalogArity(name);
    if (args.size() != arity) { return reject(s, id, "Wrong argument count: " + name); }
    for (let i = 0; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        let target = catalogArgType(name, i);
        let actual = inferExpected(s, arg, target);
        requireType(s, arg, actual, target, "Expected " + target + " for " + name);
    }
    return catalogResult(name);
}

@private func reflectionCall(s: Scope, id: Int, name: String, args: Symbols, result: String) -> String {
    if (catalogResult(name) != "") { return catalogCall(s, id, name, args); }
    let count = args.size();
    let valid = count == 1;
    if (name == "fields") { valid = count <= 1; }
    if (name == "isSubsetType" || name == "containsType" || name == "sameType" || name == "typeArgument" || name == "Fields.append") { valid = count == 2; }
    if (name == "hasField" || name == "hasMethod") { valid = count == 2 || count == 3; }
    if (name == "arrayOf") { valid = count >= 2; }
    if (name == "recordOf") { valid = count == 1 || (count > 0 && count % 2 == 0); }
    if (!valid) { return reject(s, id, "Wrong argument count: " + name); }
    for (let i = 0; i < count; i++) {
        let arg = args.getOr(i, 0);
        let target = "Type";
        if (name == "typeOf") {
            // typeOf observes the static type without reading local storage.
            let probe = conditionalScope(s);
            for (let j = 0; j < probe.locals.size(); j++) { probe.assigned.add(probe.locals.getOr(j, 0)); }
            inferExpr(probe, arg);
            continue;
        }
        if (name == "recordOf" && count == 1) { target = "Fields"; }
        else if ((name == "recordOf" || name == "Fields.append") && i % 2 == 0) { target = "String"; }
        else if ((name == "hasField" || name == "hasMethod") && i == 1) { target = "String"; }
        else if ((name == "arrayOf" || name == "typeArgument") && i > 0) { target = "Int"; }
        let actual = inferExpected(s, arg, target);
        requireType(s, arg, actual, target, "Expected " + target + " for " + name);
        if (i == 0 && (name == "fields" || name == "fieldCount" || name == "bitWidth")) {
            let ty = typeOperand(s, arg);
            if (ty != "" && name == "bitWidth" && numericWidth(ty) == 0) {
                return reject(s, arg, "bitWidth expects a numeric type");
            }
            if (ty != "" && name != "bitWidth" && recordFor(s, ty) == 0 && familyName(ty) == "") {
                return reject(s, arg, name + " expects a struct type");
            }
        }
    }
    return result;
}

@private func displayConstraint(t: AstTree, p: Int) -> String {
    let ty = childOf(t, p, "type");
    if (astNode(t, ty).count == 2) {
        let child = astAt(t, ty, 1).child;
        if (kindOf(t, child) == "NamedType") { return textOf(t, child, "name"); }
    }
    return constraintName(t, p);
}

// Explain the same visible overload set that participated in resolution.
@private func overloadError(s: Scope, id: Int, name: String, reason: String, args: Symbols, functions: Symbols) -> String {
    let a = s.analysis;
    if (!s.checking || a.issues.size() > 0) { return ""; }
    reject(s, id, reason + name);
    let t = a.tree;
    let types = "";
    for (let i = 0; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        if (kindOf(t, arg) == "NamedArg") { arg = childOf(t, arg, "value"); }
        if (i != 0) { types = types + ", "; }
        types = types + a.types.getOr(arg, "?");
    }
    a.issues.push(Issue(0, "arguments (" + types + ")"));
    for (let i = 0; i < functions.size() && i < 3; i++) {
        let fn = functions.getOr(i, 0);
        let params = parameters(t, fn);
        let signature = "";
        let rules = "";
        let failure = "";
        let index = 0;
        for (let j = 0; j < params.size(); j++) {
            let p = params.getOr(j, 0);
            let ty = signatureType(a, p, "type");
            let label = declName(t, p);
            if (ty == "Type" && !a.names.metadata.contains(fn)) {
                let rule = displayConstraint(t, p);
                if (rule != "") {
                    if (rules == "") { rules = " requires "; } else { rules = rules + ", "; }
                    rules = rules + label + ": " + rule;
                }
                continue;
            }
            if (index > 0) { signature = signature + ", "; }
            let display = ty;
            if (ty == "Float") { display = "Float64"; }
            signature = signature + label + ": " + display;
            if (childOf(t, p, "defaultValue") != 0) { signature = signature + " = ..."; }
            if (functions.size() == 1 && rules != "" && index < args.size()) {
                let actual = a.types.getOr(args.getOr(index, 0), "");
                for (let k = 0; k < j; k++) {
                    let typeParam = params.getOr(k, 0);
                    if (declName(t, typeParam) != ty || actual == "") { continue; }
                    let rule = displayConstraint(t, typeParam);
                    if ((rule == "Integer" || rule == "Numeric" || rule == "Unsigned" || rule == "Signed" || rule == "Floating") && !satisfies(rule, actual)) {
                        failure = actual + " does not satisfy " + rule;
                    }
                }
            }
            index++;
        }
        a.issues.push(Issue(0, "candidate " + name + "(" + signature + ")" + rules));
        if (failure != "") { a.issues.push(Issue(0, failure)); }
    }
    if (functions.size() > 3) {
        a.issues.push(Issue(0, toString(functions.size() - 3) + " more candidates omitted"));
    }
    return "";
}

@private func checkRecordArgs(s: Scope, id: Int, record: Int, args: Symbols) -> String {
    let a = s.analysis;
    let t = a.tree;
    let layout = recordLayout(a, record);
    let body = layout.body;
    let fields = astNode(t, body);
    let name = declName(t, record);
    let used = makeAssigned();
    let named = false;
    for (let i = 0; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        let index = i;
        if (kindOf(t, arg) == "NamedArg") {
            named = true;
            let label = textOf(t, arg, "name");
            index = 0;
            while (index < fields.count) {
                let item = astAt(t, body, index);
                if (declName(t, item.child) == label) { break; }
                index++;
            }
            if (index == fields.count) { return reject(s, arg, "Unknown field: " + label); }
            arg = childOf(t, arg, "value");
        } else if (named) { return reject(s, arg, "Positional argument after named argument"); }
        if (index >= fields.count) { return reject(s, id, "Too many arguments: " + name); }
        let field = astAt(t, body, index);
        let key = declName(t, field.child);
        if (!used.add(field.child)) { return reject(s, arg, "Duplicate argument: " + key); }
        let target = recordField(t, layout, field.child);
        requireType(s, arg, inferExpected(s, arg, target), target, "Argument type mismatch: " + key);
    }
    for (let i = 0; i < fields.count; i++) {
        let field = astAt(t, body, i);
        if (!used.contains(field.child) && childOf(t, field.child, "initializer") == 0) {
            return reject(s, id, "Missing argument: " + declName(t, field.child));
        }
    }
    return name;
}

@private func callType(s: Scope, id: Int, expected: String) -> String {
    let a = s.analysis;
    let t = a.tree;
    let target = expected;
    // Nested generic calls are visited again without a result hint. Reuse the
    // type already chosen by context so a later pass does not erase it.
    if (target == "" && a.types.getOr(id, "") != "") { target = a.types.getOr(id, ""); }
    let callee = childOf(t, id, "callee");
    let name = callName(t, callee);
    let alias = constantType(s, name);
    if (alias != "") { name = alias; }
    let args = makeSymbols();
    let receiver = 0;
    if (kindOf(t, callee) == "MemberExpr") {
        let object = childOf(t, callee, "object");
        let base = object;
        while (kindOf(t, base) == "MemberExpr") { base = childOf(t, base, "object"); }
        let key = textOf(t, base, "name");
        if (kindOf(t, base) != "Identifier" || localId(s, key, 0) != 0 || key == "self" || key == "super") {
            // Only desugar calls with a visible free function. A callable
            // field still uses the indirect-call path; packages are not values.
            name = "";
            let member = textOf(t, childOf(t, callee, "member"), "name");
            let members = matchingFunctions(s, member);
            for (let i = 0; i < members.size(); i++) {
                if (!matchesFunction(s, members.getOr(i, 0), member)) { continue; }
                let ty = inferExpr(s, object);
                if (pointerBase(ty) != "") { ty = pointerBase(ty); }
                if (fieldType(s, 0, ty, member) != "") { break; }
                let owner = recordFor(s, ty);
                if (objectKind(kindOf(t, owner)) && kindOf(t, objectMember(a, owner, member)) == "FunctionDecl") { break; }
                receiver = object;
                args.push(receiver);
                name = member;
                break;
            }
        }
    }
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field == "arguments") { args.push(item.child); }
    }
    if (name == "" && kindOf(t, callee) == "MemberExpr") {
        let ty = inferExpr(s, childOf(t, callee, "object"));
        let methodName = textOf(t, childOf(t, callee, "member"), "name");
        let signature = irMethod(ty, methodName);
        if (signature != "") {
            let parts = fnParts(signature);
            if (parts.size() != args.size() + 1) { return reject(s, id, "Wrong argument count: " + methodName); }
            for (let i = 0; i < args.size(); i++) {
                let arg = args.getOr(i, 0);
                let formal = parts.getOr(i, "");
                requireType(s, arg, inferExpected(s, arg, formal), formal, "Argument type mismatch: " + methodName);
            }
            return parts.getOr(args.size(), "");
        }
        let owner = recordFor(s, ty);
        if (objectKind(kindOf(t, owner))) {
            let member = childOf(t, callee, "member");
            let key = textOf(t, member, "name");
            let method = objectMember(a, owner, key);
            if (kindOf(t, method) != "FunctionDecl") { return reject(s, member, "Unknown method: " + ty + "." + key); }
            let params = parameters(t, method);
            if (params.size() != args.size()) { return reject(s, id, "Wrong argument count"); }
            for (let i = 0; i < args.size(); i++) {
                let arg = args.getOr(i, 0);
                let target = annotation(t, params.getOr(i, 0), "type");
                requireType(s, arg, inferExpected(s, arg, target), target, "Argument type mismatch");
            }
            a.bindings.put(callee, method);
            return annotation(t, method, "result");
        }
    }
    if (kindOf(t, callee) == "CallExpr") {
        let family = textOf(t, childOf(t, callee, "callee"), "name");
        let decl = genericRecord(s, family);
        if (kindOf(t, decl) == "GenericStructDecl" && localId(s, family, 0) == 0) {
            let explicit = makeTypeParts();
            let inner = astNode(t, callee);
            for (let i = 0; i < inner.count; i++) {
                let item = astAt(t, callee, i);
                if (item.field != "arguments") { continue; }
                let ty = substitute(s, canonicalType(textOf(t, item.child, "name")));
                if (!knownType(s, ty)) { return reject(s, item.child, "Unknown type: " + ty); }
                explicit.push(ty);
            }
            let params = parameters(t, decl);
            if (explicit.size() != params.size()) { return reject(s, callee, "Wrong type argument count: " + family); }
            return constructRecord(s, id, decl, args, appliedName(explicit, family));
        }
        if (family != "" && localId(s, family, 0) == 0 && inferExpr(s, callee) == "Type") {
            let generated = evaluateConstant(s, callee);
            if (generated.kind != "Type") { return reject(s, callee, "Expected generated type"); }
            let record = recordFor(s, generated.text);
            if (record == 0) { return reject(s, callee, "Expected generated record"); }
            a.bindings.put(callee, record);
            return checkRecordArgs(s, id, record, args);
        }
    }
    if (kindOf(t, callee) == "MemberExpr" && textOf(t, childOf(t, callee, "member"), "name") == "append" && name == "") {
        let receiver = childOf(t, callee, "object");
        if (inferExpr(s, receiver) == "Fields") { return reflectionCall(s, id, "Fields.append", args, "Fields"); }
    }
    if (name == "" || localId(s, name, 0) != 0) {
        let ty = inferExpr(s, callee);
        let parts = fnParts(ty);
        let decl = localId(s, name, 0);
        let collect = s.inference && !s.checking && decl != 0 && (ty == "" || s.hints.contains(decl));
        if (collect && parts.size() == 0) {
            for (let i = 0; i < args.size(); i++) { inferExpr(s, args.getOr(i, 0)); }
            collectInputs(s, decl, args);
            return "";
        }
        if (ty == "Type" && a.meta.deferred.contains(id) && args.size() == 1) {
            let input = inferExpr(s, args.getOr(0, 0));
            if (input == "$IRScalar" || numericWidth(input) > 0) { return "$IRScalar"; }
        }
        if (parts.size() == 0) { return reject(s, callee, "Not callable: " + name); }
        if (parts.size() != args.size() + 1) { return reject(s, id, "Wrong argument count"); }
        for (let i = 0; i < args.size(); i++) {
            let arg = args.getOr(i, 0);
            let target = parts.getOr(i, "");
            let actual = inferExpected(s, arg, target);
            requireType(s, arg, actual, target, "Argument type mismatch");
        }
        if (collect) { collectInputs(s, decl, args); }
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
    if (family > 0 && familyName(target) == name && mentions(target, "_")) { return constructRecord(s, id, family, args, target); }
    if (family > 0) { return constructGeneric(s, id, family, args); }
    if (name == "eval") {
        let builtinEval = true;
        let evals = namedFunctions(a, name);
        for (let i = 0; i < evals.size(); i++) {
            let fn = evals.getOr(i, 0);
            if (declName(t, fn) == name && visibleDecl(s, fn)) { builtinEval = false; break; }
        }
        if (builtinEval) {
            let arg = args.getOr(0, 0);
            if (args.size() != 1 || kindOf(t, arg) == "NamedArg") { return reject(s, id, "Expected eval(expression)"); }
            let result = inferExpr(s, arg);
            if (s.checking && result != "") {
                stageExpression(s, id, arg, result);
            }
            return result;
        }
    }
    let record = recordFor(s, name);
    if (objectKind(kindOf(t, record))) {
        if (kindOf(t, record) != "OOClassDecl") { return reject(s, id, "Expected class: " + name); }
        let fields = objectFields(a, record);
        if (args.size() > fields.size()) { return reject(s, id, "Wrong field count: " + name); }
        let values = constructorValues(a, id, fields);
        if (values.size() != fields.size()) { return reject(s, id, "Invalid constructor arguments: " + name); }
        for (let i = 0; i < fields.size(); i++) {
            let field = fields.getOr(i, 0);
            let arg = values.getOr(i, 0);
            if (arg != 0) {
                let target = annotation(t, field, "type");
                requireType(s, arg, inferExpected(s, arg, target), target, "Field type mismatch");
            }
            else if (childOf(t, field, "initializer") == 0) { return reject(s, id, "Missing field: " + declName(t, field)); }
        }
        a.bindings.put(callee, record);
        return name;
    }
    let overloads = makeSymbols();
    let owner = fileOf(t, callee);
    let candidates = matchingFunctions(s, name);
    if (owner != s.unit) {
        // A qualified callee copied from a macro uses the defining file's imports.
        let split = rfind(name, ".");
        if (split > 0) {
            let leaf = name[split + 1:len(name)];
            let imported = namedFunctions(a, leaf);
            for (let i = 0; i < imported.size(); i++) {
                let fn = imported.getOr(i, 0);
                let key = toString(owner) + ":" + toString(fileOf(t, fn));
                if (!privateDecl(a, fn) && a.names.functions.getOr(fn, "") == leaf &&
                    a.names.imports.getOr(key, "") == name[0:split]) { overloads.push(fn); }
            }
        }
        candidates = namedFunctions(a, name);
    }
    for (let i = 0; i < candidates.size(); i++) {
        let fn = candidates.getOr(i, 0);
        if (clonedFunction(a, fn)) { continue; }
        if (owner != s.unit) {
            if (fileOf(t, fn) == owner && a.names.functions.getOr(fn, "") == name) { overloads.push(fn); }
        } else if (matchesFunction(s, fn, name)) { overloads.push(fn); }
    }
    if (overloads.size() == 0 && args.size() == 1 && (name == "sizeOf" || name == "alignOf" || name == "bitWidth")) {
        let arg = args.getOr(0, 0);
        let ty = typeOperand(s, arg);
        if (callName(t, childOf(t, arg, "callee")) == "underlyingType") {
            let decl = recordFor(s, typeOperand(s, singleArgument(t, arg)));
            if (kindOf(t, decl) != "EnumDecl") { return reject(s, arg, "Expected enum type"); }
            ty = annotation(t, decl, "underlying");
            if (ty == "") { ty = "Int"; }
        }
        if (ty != "") {
            let shape = nativeLayout(s, ty);
            if (shape.alignment == 0) { return reject(s, id, "Unsupported type layout"); }
            if (name == "sizeOf") { return layoutNumber(s, id, shape.bytes); }
            if (name == "alignOf") { return layoutNumber(s, id, shape.alignment); }
            if (numericWidth(ty) > 0) { return layoutNumber(s, id, numericWidth(ty)); }
        }
    }
    if (overloads.size() == 0 && args.size() == 1 && (name == "isEnum" || name == "isUnion" || name == "isStruct")) {
        let arg = args.getOr(0, 0);
        let ty = typeOperand(s, arg);
        if (ty != "") {
            let kind = kindOf(t, recordFor(s, ty));
            let yes = (name == "isEnum" && kind == "EnumDecl") || (name == "isUnion" && kind == "UnionDecl") ||
                (name == "isStruct" && (kind == "StructDecl" || kind == "RecordSpecialization"));
            if (s.checking) {
                let bit = Int64(0);
                if (yes) { bit = Int64(1); }
                a.names.numbers.put(id, bit);
            }
            noteType(a, arg, "Type");
            a.bindings.put(arg, recordFor(s, ty));
            return "Bool";
        }
    }
    if (kindOf(t, record) == "EnumDecl") { return reject(s, id, "Cannot construct enum: " + name); }
    if (kindOf(t, record) == "UnionDecl") {
        a.bindings.put(callee, record);
        return unionInit(s, id, name, args.getOr(0, 0), args.size());
    }
    let found = overloads.size();
    // Keep the concrete name for lowering. Type-valued expressions go through reflectionCall.
    if (found == 0 && record == 0 && name == "typeName" && args.size() == 1) {
        let arg = args.getOr(0, 0);
        if (kindOf(t, arg) == "Identifier") {
            let label = textOf(t, arg, "name");
            let local = localId(s, label, 0);
            if (local == 0) {
                let ty = typeOperand(s, arg);
                if (ty == "") { return reject(s, arg, "Unknown type: " + label); }
                noteType(a, arg, ty);
                return "String";
            }
            if (a.types.getOr(local, "") != "Type") {
                return reject(s, arg, "Expected a type, use typeOf(" + label + ") for a value");
            }
        }
    }
    if (found == 0 && record == 0 && name == "replace" && ownsUnit(a, s.unit)) {
        if (args.size() != 2 || kindOf(t, args.getOr(0, 0)) == "NamedArg" || kindOf(t, args.getOr(1, 0)) == "NamedArg") {
            return reject(s, id, "replace expects a destination and a replacement value");
        }
        let dest = args.getOr(0, 0);
        let destKind = kindOf(t, dest);
        if (destKind != "Identifier" && destKind != "MemberExpr" && destKind != "IndexExpr" &&
            !(destKind == "UnaryExpr" && textOf(t, dest, "op") == "*")) {
            return reject(s, dest, "replace requires a managed destination");
        }
        let ty = inferExpr(s, dest);
        if (!managedValue(a, dest, ty)) {
            return reject(s, dest, "replace requires a managed destination");
        }
        let incoming = inferExpected(s, args.getOr(1, 0), ty);
        if (incoming != ty) { return reject(s, args.getOr(1, 0), "Replacement type mismatch"); }
        checkCopied(s, args.getOr(1, 0), ty);
        return ty;
    }
    let storageOp = name == "$storage_drop" || name == "$storage_move" || name == "$storage_swap" ||
        name == "$storage_init" || name == "$storage_replace";
    let builtin = storageOp || name == "view" || name == "len" || numericWidth(canonicalType(name)) > 0;
    if (found == 0 && record == 0 && !builtin) {
        if (a.meta.deferred.contains(id) && (name == "irFunction" || name == "irCall" ||
            name == "irReturnValue" || name == "irBody" || name == "irArgument" || name == "foldIRValue")) {
            let count = 1;
            if (name == "irArgument") { count = 2; }
            if (args.size() != count) { return reject(s, id, "Wrong argument count: " + name); }
            let input = args.getOr(0, 0);
            let ty = inferExpr(s, input);
            if (name == "irFunction" && ty == "IRNode") { return "$IRFunction"; }
            if (name == "irCall" && ty == "IRNode") { return "$IRCall"; }
            if (name == "irArgument" && ty == "$IRCall" && inferExpr(s, args.getOr(1, 0)) == "Int") { return "IRNode"; }
            if (name == "irBody" && ty == "$IRFunction") { return "IRNode"; }
            if ((name == "irReturnValue" || name == "foldIRValue") && ty == "IRNode") { return "IRNode"; }
            return reject(s, input, "Expected reflected argument for " + name);
        }
        if (name == "irOf" || name == "irConstant" || name == "syntaxError") {
            if (args.size() != 1) { return reject(s, id, "Wrong argument count: " + name); }
            let arg = args.getOr(0, 0);
            let ty = inferExpr(s, arg);
            if (name == "syntaxError") {
                requireType(s, arg, ty, "String", "Expected String");
                return expected;
            }
            if (name == "irOf" && kindOf(t, a.bindings.getOr(arg, 0)) != "FunctionDecl") {
                return reject(s, arg, "irOf expects a named function");
            }
            if (name == "irConstant" && ty != "$IRScalar" && (!scalarType(ty) || ty == "Void")) {
                return reject(s, arg, "Expected scalar constant");
            }
            return "IRNode";
        }
        let reflected = reflectionResult(name);
        if (reflected != "") { return reflectionCall(s, id, name, args, reflected); }
        return reject(s, callee, "Unknown function: " + name);
    }
    let explicit = makeTypeParts();
    let runtimeArgs = args;
    if (record == 0 && !builtin) {
        // A leading type is an explicit specialization argument for a
        // generic overload, but a value for a metadata overload.
        while (runtimeArgs.size() > 0) {
            let ty = typeOperand(s, runtimeArgs.getOr(0, 0));
            if (ty == "") { break; }
            explicit.push(ty);
            if (explicit.size() == 1) { runtimeArgs = args.clone(); }
            runtimeArgs.removeAt(0);
        }
    }
    let named = false;
    if (record != 0) {
        a.bindings.put(callee, record);
        return checkRecordArgs(s, id, record, args);
    }
    for (let i = 0; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        if (!builtin && kindOf(t, arg) == "NamedArg") {
            named = true;
            let label = textOf(t, arg, "name");
            for (let j = 0; j < i; j++) {
                let prior = args.getOr(j, 0);
                if (kindOf(t, prior) == "NamedArg" && textOf(t, prior, "name") == label) {
                    return reject(s, arg, "Duplicate argument: " + label);
                }
            }
            arg = childOf(t, arg, "value");
        }
        if (arg == receiver) { continue; }
        if (!builtin && found == 1 && kindOf(t, arg) == "ListNode" && !named && explicit.size() == 0) {
            // A rectangular literal needs its outer rank before inferring rows.
            let fn = overloads.getOr(0, 0);
            let param = parameters(t, fn).getOr(i, 0);
            let target = signatureType(a, param, "type");
            if (axes(arrayShape(target)).size() > 1) { inferExpected(s, arg, target); continue; }
        }
        if (builtin) { inferExpr(s, arg); }
        else { inferArgument(s, arg); }
    }
    if (numericWidth(canonicalType(name)) > 0 && args.size() == 1) {
        let src = a.types.getOr(args.getOr(0, 0), "");
        if (kindOf(t, recordFor(s, src)) == "EnumDecl" && !floating(canonicalType(name))) { return canonicalType(name); }
        if (numericWidth(src) == 0 && src != "$IRScalar") { return reject(s, id, "Invalid conversion"); }
        return canonicalType(name);
    }
    if (name == "view" && args.size() == 1 && a.types.getOr(args.getOr(0, 0), "") == "String") {
        return "[]const UInt8";
    }
    if (storageOp) {
        let count = 2;
        if (name == "$storage_drop") { count = 1; }
        if (args.size() == count && (count == 1 ||
            a.types.getOr(args.getOr(0, 0), "") == a.types.getOr(args.getOr(1, 0), ""))) { return "Void"; }
    }
    if (name == "len" && args.size() == 1) {
        let ty = a.types.getOr(args.getOr(0, 0), "");
        if (ty == "$IRScalar" || ty == "String" || arrayElement(ty) != "" || sliceElement(ty) != "") { return "Int"; }
    }
    let selectedArgs = args;
    let best = -1;
    let selected = 0;
    let instance = makeTypeArgs();
    let result = "";
    let tied = false;
    let frontier = makeSymbols();
    let matches = makeCandidateMatches();
    let only = overloads.getOr(0, 0);
    for (let i = 0; i < found; i++) {
        let fn = overloads.getOr(i, 0);
        let metadata = a.names.metadata.contains(fn);
        let values = runtimeArgs;
        let supplied = explicit;
        if (metadata) { values = args; supplied = makeTypeParts(); }
        let aligned = values;
        if (named) { aligned = orderedArgs(t, fn, values, metadata); }
        if (aligned.size() < values.size()) { continue; }
        let matchResult = candidate(s, fn, aligned, target, found == 1, supplied);
        if (matchResult.score < 0) { continue; }
        if (found > 1) { matches.put(fn, matchResult); }
        if (best < 0 || matchResult.score < best) {
            frontier.clear();
            frontier.push(fn);
            best = matchResult.score;
            result = matchResult.result;
            selected = fn;
            selectedArgs = aligned;
            instance = matchResult.bound;
            tied = false;
        } else if (matchResult.score == best) { frontier.push(fn); tied = true; }
    }
    if (tied) {
        let winner = narrowestDomain(s, frontier);
        if (winner != 0) {
            tied = false;
            selected = winner;
            selectedArgs = runtimeArgs;
            if (a.names.metadata.contains(winner)) { selectedArgs = args; }
            if (named) { selectedArgs = orderedArgs(t, winner, selectedArgs, a.names.metadata.contains(winner)); }
            // Reuse the successful probe, including its original bindings.
            let chosen = matches.getOr(winner, Candidate(-1, "", makeTypeArgs()));
            instance = chosen.bound;
            result = chosen.result;
        }
    }
    if (found == 0) { return reject(s, callee, "Unknown function: " + name); }
    let suppliedCount = args.size();
    if (selected == 0 && found == 1) {
        if (!a.names.metadata.contains(only)) { args = runtimeArgs; }
        if (named) { args = orderedArgs(t, only, args, a.names.metadata.contains(only)); }
        let params = parameters(t, only);
        if (params.size() == args.size()) {
            for (let i = 0; i < args.size(); i++) {
                let arg = args.getOr(i, 0);
                if (arg == 0) { continue; }
                let target = signatureType(a, params.getOr(i, 0), "type");
                if (kindOf(t, arg) == "IntLiteral" && numericWidth(target) > 0 && !floating(target)
                    && argumentCost(s, arg, a.types.getOr(arg, ""), target) < 0) {
                    return reject(s, id, "Integer literal out of range");
                }
                if (target == "Type") { break; }
                if (argumentCost(s, arg, a.types.getOr(arg, ""), target) < 0) {
                    return typeMismatch(s, arg, "Argument type mismatch: " + declName(t, params.getOr(i, 0)), target, a.types.getOr(arg, ""));
                }
            }
        }
    }
    if (selected == 0 && found == 1 && runtimeGeneric(a, only) && explicit.size() == 1 &&
        runtimeArgs.size() == 0 && suppliedCount == 1) {
        let params = parameters(t, only);
        let key = declName(t, params.getOr(0, 0));
        let actual = explicit.getOr(0, "");
        let homogeneous = signatureType(a, only, "result") == key && params.size() > 1;
        for (let i = 1; homogeneous && i < params.size(); i++) {
            if (signatureType(a, params.getOr(i, 0), "type") != key) { homogeneous = false; }
        }
        if (!homogeneous) { return reject(s, id, "Partial binding requires homogeneous T arguments and result"); }
        let bound = makeTypeArgs();
        bound.put(key, actual);
        let parts = makeTypeParts();
        for (let i = 1; i < params.size(); i++) { parts.push(actual); }
        parts.push(actual);
        return bindFunction(s, callee, only, bound, appliedName(parts, "Fn"));
    }
    if (selected == 0) { return overloadError(s, id, name, "No matching overload: ", runtimeArgs, overloads); }
    if (tied) { return overloadError(s, id, name, "Ambiguous overload: ", runtimeArgs, overloads); }
    let selectedParams = parameters(t, selected);
    let used = 0;
    for (let i = 0; i < selectedParams.size() && used < selectedArgs.size(); i++) {
        let formal = signatureType(a, selectedParams.getOr(i, 0), "type");
        if (formal == "Type" && !a.names.metadata.contains(selected)) { continue; }
        let arg = selectedArgs.getOr(used, 0);
        if (arg == 0) { used++; continue; }
        if (kindOf(t, arg) == "LambdaExpr" || kindOf(t, arg) == "NullLiteral" || familyName(formal) == "CFn" || pendingCall(a, arg)) {
            inferExpected(s, arg, applyTypes(instance, formal));
        }
        used++;
    }
    if (receiver != 0) { a.bindings.put(childOf(t, callee, "member"), selected); }
    if (s.checking) { checkBorrowArgs(s, id, selected, selectedArgs); }
    return bindFunction(s, callee, selected, instance, result);
}

@private func argMode(t: AstTree, site: Int) -> String {
    let arg = site;
    if (kindOf(t, arg) == "NamedArg") { arg = childOf(t, arg, "value"); }
    if (kindOf(t, arg) != "UnaryExpr") { return ""; }
    let op = textOf(t, arg, "op");
    if (op == "ref" || op == "mut ref") { return op; }
    return "";
}

@private func checkBorrowArgs(s: Scope, id: Int, selected: Int, args: Symbols) -> Void {
    let t = s.analysis.tree;
    let params = parameters(t, selected);
    let used = 0;
    for (let i = 0; i < params.size() && used < args.size(); i++) {
        let param = params.getOr(i, 0);
        if (signatureType(s.analysis, param, "type") == "Type" && !s.analysis.names.metadata.contains(selected)) { continue; }
        let arg = args.getOr(used, 0);
        used++;
        let expected = borrowMode(t, childOf(t, param, "type"));
        let actual = argMode(t, arg);
        if (ownsUnit(s.analysis, s.unit)) {
            let pointer = pointerBase(signatureType(s.analysis, param, "type")) != "";
            if (expected != actual && !(expected == "" && actual != "" && pointer)) {
                let message = "Borrow mode mismatch for " + declName(t, param);
                if (expected != "") { message = message + ": expected " + expected; }
                reject(s, arg, message);
            }
            if (expected == "" && actual != "" && pointer) { verifyLegacyPointer(s, arg, selected, param); }
            if (expected == "" && actual == "") { checkCopied(s, arg, signatureType(s.analysis, param, "type")); }
        } else if (expected == "mut ref") {
            let place = arg;
            if (kindOf(t, place) == "NamedArg") { place = childOf(t, place, "value"); }
            if (kindOf(t, place) != "Identifier" && kindOf(t, place) != "MemberExpr" && kindOf(t, place) != "IndexExpr") {
                reject(s, arg, "Expected writable storage for mut ref " + declName(t, param));
            }
        }
    }
}

@private func bindFunction(s: Scope, id: Int, selected: Int, instance: TypeArgs, result: String) -> String {
    let a = s.analysis;
    let concrete = instance.size() > 0;
    for (let i = 0; concrete && i < instance.size(); i++) {
        let key = instance.keyOr(i, "");
        if (instance.getOr(key, "") == "" || instance.getOr(key, "") == key) { concrete = false; }
    }
    if (concrete && s.checking) {
        let seen = false;
        for (let i = 0; i < a.instances.size(); i++) {
            let old = a.instances.getOr(i, specialization(0, makeTypeArgs()));
            if (old.fn == selected && sameTypes(old.actual, instance)) { a.calls.put(id, i); seen = true; break; }
        }
        if (!seen) {
            if (a.instances.size() >= 1024) { return reject(s, id, "Generic specialization limit exceeded"); }
            a.calls.put(id, a.instances.size());
            a.instances.push(specialization(selected, instance));
        }
    }
    a.bindings.put(id, selected);
    return result;
}

@private func allocationType(s: Scope, id: Int) -> String {
    let a = s.analysis;
    let t = a.tree;
    let element = substitute(s, annotation(t, id, "type"));
    if (element == "float") { element = "Float"; }
    if (element == "Void" || !knownType(s, element)) { return reject(s, id, "Invalid array element type"); }
    let node = astNode(t, id);
    let rank = 0;
    let shape = "";
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field == "type") { continue; }
        if (item.field == "arguments") { return reject(s, id, "Expected array allocation"); }
        let ty = inferExpr(s, item.child);
        if (numericWidth(ty) == 0 || floating(ty)) { return reject(s, item.child, "Expected integer array length"); }
        let n = constantInt(t, item.child, a.bindings, a.types);
        if (n.ok && n.value < 0) { return reject(s, item.child, "Negative array length"); }
        if (rank > 0) { shape = shape + ","; }
        rank++;
    }
    if (rank == 0) { return reject(s, id, "Expected array allocation"); }
    if (node.kind == "NewRows") { return "[[" + element + ";];]"; }
    return "[" + element + ";" + shape + "]";
}

@private func cellOffset(a: Analysis, id: Int, shape: String) -> Int {
    let t = a.tree;
    let node = astNode(t, id);
    let dims = axes(shape);
    let offset = 0;
    let axis = 0;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field != "indices") { continue; }
        let index = constantInt(t, item.child, a.bindings, a.types);
        if (!index.ok || index.value < 0) { return -1; }
        offset = offset * fixedLength(dims.getOr(axis, "")) + index.value;
        axis++;
    }
    return offset;
}

@private func markCell(s: Scope, id: Int) -> Void {
    let a = s.analysis;
    let obj = childOf(a.tree, id, "object");
    let decl = a.bindings.getOr(obj, 0);
    if (!s.checking || decl == 0 || s.assigned.contains(decl)) { return; }
    let ty = a.types.getOr(decl, "");
    let n = trackedLength(ty);
    if (n <= 0) { return; }
    let offset = cellOffset(a, id, arrayShape(ty));
    if (offset < 0 || offset >= n) { return; }
    s.assigned.add(elementId(a, decl, offset));
    for (let i = 0; i < n; i++) {
        if (!s.assigned.contains(elementId(a, decl, i))) { return; }
    }
    s.assigned.add(decl);
}

// Keep borrowed views distinct from both owned heap arrays and strings.
// Re-slicing preserves the access mode of the original storage.
@private func sliceElement(name: String) -> String {
    if (startsWith(name, "[]const ")) { return name[8:len(name)]; }
    if (startsWith(name, "[]")) { return name[2:len(name)]; }
    return "";
}

@private func sliceBound(s: Scope, id: Int, fallback: Int64, length: Int64) -> Int64 {
    if (id == 0) { return fallback; }
    let a = s.analysis;
    let ty = inferExpr(s, id);
    if (ty == "$IRScalar") { return Int64(-1); }
    if (numericWidth(ty) == 0 || floating(ty)) {
        reject(s, id, "Expected integer slice bound");
        return Int64(-1);
    }
    let value = Int64(-1);
    if (kindOf(a.tree, id) == "IntLiteral") {
        let lit = astGet(a.tree, id, "value");
        value = lit.number;
    } else {
        let n = constantInt(a.tree, id, a.bindings, a.types);
        if (!n.ok) { return Int64(-1); }
        value = Int64(n.value);
    }
    if (value < Int64(0)) { reject(s, id, "Negative slice bound"); }
    if (length >= Int64(0) && value > length) { reject(s, id, "Slice bound out of range"); }
    return value;
}

@private func sliceType(s: Scope, id: Int) -> String {
    let t = s.analysis.tree;
    let base = childOf(t, id, "object");
    let ty = inferExpr(s, base);
    let length = Int64(-1);
    let element = arrayElement(ty);
    if (element != "") {
        if (!scalarType(element) && (recordFor(s, element) == 0 || managedValue(s.analysis, id, element))) {
            return reject(s, id, "Expected a scalar or unmanaged record array");
        }
        if (kindOf(t, base) != "Identifier" && !(heapArray(ty) && kindOf(t, base) == "MemberExpr")) { return reject(s, base, "Cannot borrow a temporary array"); }
        length = Int64(fixedLength(arrayShape(ty)));
        let decl = s.analysis.bindings.getOr(base, 0);
        let writable = heapArray(ty) || (kindOf(t, decl) == "VarDecl" && kindOf(t, childOf(t, decl, "type")) != "ConstType");
        if (writable) { ty = "[]" + element; }
        else { ty = "[]const " + element; }
    } else if (ty == "$IRScalar") {
        sliceBound(s, childOf(t, id, "lower"), Int64(0), length);
        sliceBound(s, childOf(t, id, "upper"), length, length);
        return "String";
    } else if (ty == "String") {
        let lo = childOf(t, id, "lower");
        let hi = childOf(t, id, "upper");
        if ((lo != 0 && inferExpr(s, lo) != "Int") || (hi != 0 && inferExpr(s, hi) != "Int")) {
            return reject(s, id, "Expected Int slice bounds");
        }
        return "String";
    } else if (sliceElement(ty) == "") { return reject(s, base, "Slicing requires a string or array"); }
    let lower = sliceBound(s, childOf(t, id, "lower"), Int64(0), length);
    let upper = sliceBound(s, childOf(t, id, "upper"), length, length);
    if (upper >= Int64(0) && lower > upper) { return reject(s, id, "Reversed slice bounds"); }
    return ty;
}

@private func partialField(s: Scope, projection: Int) -> Int {
    let a = s.analysis;
    let t = a.tree;
    let root = childOf(t, projection, "object");
    if (kindOf(t, projection) != "MemberExpr" || kindOf(t, root) != "Identifier") { return 0; }
    let decl = localId(s, textOf(t, root, "name"), 0);
    if (decl == 0 || s.assigned.contains(decl) || kindOf(t, decl) != "VarDecl") { return 0; }
    let ty = a.types.getOr(decl, "");
    if (kindOf(t, recordFor(s, ty)) != "StructDecl") { return 0; }
    let member = childOf(t, projection, "member");
    let part = fieldType(s, member, ty, textOf(t, member, "name"));
    let field = a.bindings.getOr(member, 0);
    if (field == 0) { return 0; }
    a.bindings.put(root, decl);
    noteType(a, root, ty);
    noteType(a, projection, part);
    return fieldSlot(a, decl, field);
}

@private func assignField(s: Scope, owner: Int, slot: Int, target: Int, ty: String) -> Void {
    let a = s.analysis;
    let t = a.tree;
    if (kindOf(t, target) == "IndexExpr") {
        let count = trackedLength(ty);
        let offset = cellOffset(a, target, arrayShape(ty));
        if (offset < 0 || offset >= count) { return; }
        s.assigned.add(elementId(a, slot, offset));
        for (let i = 0; i < count; i++) {
            if (!s.assigned.contains(elementId(a, slot, i))) { return; }
        }
    }
    s.assigned.add(slot);
    let body = childOf(t, recordFor(s, a.types.getOr(owner, "")), "body");
    let fields = astNode(t, body);
    for (let i = 0; i < fields.count; i++) {
        if (!s.assigned.contains(fieldSlot(a, owner, astAt(t, body, i).child))) { return; }
    }
    s.assigned.add(owner);
}

@private func indexType(s: Scope, id: Int, writing: Bool = false, projected: String = "") -> String {
    let a = s.analysis;
    let t = a.tree;
    let base = childOf(t, id, "object");
    let decl = localId(s, textOf(t, base, "name"), 0);
    let partial = kindOf(t, base) == "Identifier" && decl != 0 && !s.assigned.contains(decl)
        && trackedLength(a.types.getOr(decl, "")) > 0;
    let obj = "";
    let slot = partialField(s, base);
    if (slot != 0) {
        obj = a.types.getOr(base, "");
        decl = slot;
        partial = !s.assigned.contains(slot);
    } else if (projected != "") { obj = projected; }
    else if (partial) {
        obj = identifier(s, base, false);
        noteType(a, base, obj);
    } else { obj = inferExpr(s, base); }
    let node = astNode(t, id);
    let count = node.count - 1;
    let element = arrayElement(obj);
    if (pointerBase(obj) != "" && pointerBase(obj) != "Void") {
        if (count != 1 || inferExpr(s, childOf(t, id, "indices")) != "Int") {
            return reject(s, id, "Expected one integer pointer index");
        }
        return pointerBase(obj);
    }
    if (sliceElement(obj) != "") {
        if (count != 1) { return reject(s, id, "Array index rank mismatch"); }
        element = sliceElement(obj);
    }
    if (obj == "IRNode") {
        if (writing || count != 1 || inferExpr(s, childOf(t, id, "indices")) != "Int") {
            return reject(s, id, "Expected one integer IR index");
        }
        return "IRNode";
    }
    if (obj == "$IRScalar") { obj = "String"; }
    if (obj == "String" || obj == "Fields") {
        let pos = childOf(t, id, "indices");
        let index = inferExpr(s, pos);
        if (count != 1 || (index != "$IRScalar" && numericWidth(index) == 0) || floating(index)) { return reject(s, id, "Expected integer index"); }
        if (obj == "Fields") {
            if (outsideBounds(t, pos, fieldExtent(s, base))) { return reject(s, pos, "Field index out of bounds"); }
            return "Field";
        }
        let size = -1;
        if (kindOf(t, base) == "StringLiteral") { size = len(textOf(t, base, "value")); }
        if (outsideBounds(t, pos, size)) { return reject(s, id, "String index out of bounds"); }
        return "UInt8";
    }
    if (element == "") { return reject(s, id, "Expected array"); }
    let shape = arrayShape(obj);
    let dims = axes(shape);
    let nested = count > 1 && dims.size() == 1 && arrayElement(element) != "";
    if (!nested && count != 1 && count != dims.size()) { return reject(s, id, "Array index rank mismatch"); }
    let axis = 0;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field != "indices") { continue; }
        let ty = inferExpr(s, item.child);
        if (numericWidth(ty) == 0 || floating(ty)) { return reject(s, item.child, "Expected integer index"); }
        let index = constantInt(t, item.child, a.bindings, a.types);
        let limit = fixedLength(shape);
        if (!nested && count > 1) { limit = fixedLength(dims.getOr(axis, "")); }
        if (index.ok && (index.value < 0 || (limit >= 0 && index.value >= limit))) {
            return reject(s, id, "Array index out of bounds");
        }
        axis++;
        if (nested && axis < count) {
            shape = arrayShape(element);
            element = arrayElement(element);
            if (element == "") { return reject(s, id, "Array index rank mismatch"); }
        }
    }
    if (s.checking && partial && !writing && !s.assigned.contains(decl)) {
        let offset = cellOffset(a, id, shape);
        if (offset < 0 || !s.assigned.contains(elementId(a, decl, offset))) {
            if (slot != 0) { return reject(s, id, "possibly uninitialized read of " + textOf(t, childOf(t, base, "object"), "name")); }
            return reject(s, id, "possibly uninitialized read of " + declName(t, decl));
        }
    }
    return element;
}

@private func writableIndex(s: Scope, target: Int) -> Bool {
    let a = s.analysis;
    let t = a.tree;
    let root = target;
    while (kindOf(t, root) == "IndexExpr") {
        root = childOf(t, root, "object");
        let owner = a.types.getOr(root, "");
        if (pointerBase(owner) != "") { return !startsWith(owner, "*const "); }
        if (owner == "String" || startsWith(owner, "[]const ")) { return false; }
        if (sliceElement(owner) != "") { return true; }
        if (heapArray(owner)) { return true; }
    }
    let decl = a.bindings.getOr(root, 0);
    if (kindOf(t, root) != "Identifier") { return false; }
    if (kindOf(t, decl) == "Parameter") { return borrowMode(t, childOf(t, decl, "type")) == "mut ref"; }
    if (kindOf(t, decl) != "VarDecl" && kindOf(t, decl) != "MoveDecl") { return false; }
    if (kindOf(t, childOf(t, decl, "type")) == "ConstType") { return false; }
    if (borrowMode(t, childOf(t, decl, "type")) == "ref") { return false; }
    let init = childOf(t, decl, "initializer");
    if (kindOf(t, decl) == "MoveDecl") { init = childOf(t, decl, "value"); }
    return !(kindOf(t, init) == "UnaryExpr" && textOf(t, init, "op") == "ref");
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
    if (kindOf(t, target) == "IndexExpr" && kindOf(t, childOf(t, target, "object")) != "MemberExpr") {
        let itemType = indexType(s, target, op == "=");
        noteType(a, target, itemType);
        if (!writableIndex(s, target)) { return reject(s, target, "Invalid assignment"); }
        let right = inferExpected(s, value, itemType);
        if (op != "=") { right = binaryResult(s, id, op[0:len(op) - 1], itemType, right); }
        if (right == "") { return reject(s, id, "Invalid assignment"); }
        requireType(s, value, right, itemType, "Invalid assignment");
        markCell(s, target);
        return itemType;
    }
    let projection = target;
    let indexed = kindOf(t, target) == "IndexExpr";
    if (indexed) { projection = childOf(t, target, "object"); }
    if (kindOf(t, projection) == "MemberExpr") {
        // A direct union store initializes the shared slot after checking the RHS.
        let object = childOf(t, projection, "object");
        let local = localId(s, textOf(t, object, "name"), 0);
        let ty = a.types.getOr(local, "");
        let fieldTypeName = "";
        let slot = partialField(s, projection);
        if (slot != 0) {
            fieldTypeName = a.types.getOr(projection, "");
            if (s.checking && !indexed && op != "=" && !s.assigned.contains(slot)) {
                return reject(s, projection, "possibly uninitialized field");
            }
        } else if (op == "=" && kindOf(t, object) == "Identifier" && kindOf(t, recordFor(s, ty)) == "UnionDecl") {
            let member = childOf(t, projection, "member");
            a.bindings.put(object, local);
            noteType(a, object, ty);
            fieldTypeName = fieldType(s, member, ty, textOf(t, member, "name"));
            noteType(a, projection, fieldTypeName);
        } else { fieldTypeName = inferExpr(s, projection); }
        if (objectKind(kindOf(t, recordFor(s, fieldTypeName)))) {
            return reject(s, target, "Managed reassignment requires owned local storage");
        }
        let base = projection;
        let assignedField = true;
        let throughPointer = false;
        while (kindOf(t, base) == "MemberExpr" || kindOf(t, base) == "IndexExpr" ||
               (kindOf(t, base) == "UnaryExpr" && textOf(t, base, "op") == "*")) {
            if (kindOf(t, base) == "MemberExpr") {
                let member = childOf(t, base, "member");
                let field = a.bindings.getOr(member, 0);
                if (field == 0 || (assignedField && kindOf(t, childOf(t, field, "type")) == "ConstType")) {
                    return reject(s, member, "Invalid field assignment");
                }
                assignedField = false;
            }
            if (kindOf(t, base) == "UnaryExpr") {
                let operand = childOf(t, base, "operand");
                if (startsWith(a.types.getOr(operand, ""), "*const ")) {
                    return reject(s, operand, "Field assignment requires a mutable local");
                }
                throughPointer = true;
                base = operand;
                continue;
            }
            let object = childOf(t, base, "object");
            let objectType = a.types.getOr(object, "");
            if (startsWith(objectType, "*const ")) {
                return reject(s, object, "Field assignment requires a mutable local");
            }
            if (pointerBase(objectType) != "") { throughPointer = true; }
            base = object;
        }
        let root = base;
        while (kindOf(t, root) == "MemberExpr" || kindOf(t, root) == "IndexExpr" ||
               (kindOf(t, root) == "UnaryExpr" && textOf(t, root, "op") == "*")) {
            if (kindOf(t, root) == "UnaryExpr") { root = childOf(t, root, "operand"); }
            else { root = childOf(t, root, "object"); }
        }
        let owner = a.bindings.getOr(root, 0);
        let baseType = a.types.getOr(root, "");
        if (pointerBase(baseType) == "" && kindOf(t, owner) == "VarDecl" &&
            kindOf(t, childOf(t, owner, "type")) == "ConstType") {
            return reject(s, root, "Invalid assignment");
        }
        if (startsWith(baseType, "*const ") || (!throughPointer &&
            (kindOf(t, root) != "Identifier" ||
             (kindOf(t, owner) != "VarDecl" && kindOf(t, owner) != "MoveDecl" &&
              kindOf(t, owner) != "Parameter" && kindOf(t, owner) != "OOClassDecl") ||
             kindOf(t, childOf(t, owner, "type")) == "ConstType"))) {
            return reject(s, root, "Field assignment requires a mutable local");
        }
        if (!throughPointer && kindOf(t, owner) == "Parameter") {
            if (ownsUnit(a, s.unit)) { return reject(s, base, "ownership: cannot write through read-only access"); }
            return reject(s, base, "Invalid assignment");
        }
        if (indexed) {
            if (arrayElement(fieldTypeName) == "") { return reject(s, target, "Invalid array index"); }
            fieldTypeName = indexType(s, target, op == "=", fieldTypeName);
            noteType(a, target, fieldTypeName);
        }
        let rhs = inferExpected(s, value, fieldTypeName);
        if (op != "=") { rhs = binaryType(op[0:len(op) - 1], fieldTypeName, rhs, s.inference); }
        if (rhs == "") { return reject(s, id, "Invalid field assignment"); }
        requireType(s, value, rhs, fieldTypeName, "Field assignment type mismatch");
        checkCopied(s, value, fieldTypeName);
        if (slot != 0) { assignField(s, owner, slot, target, a.types.getOr(projection, "")); }
        else { s.assigned.add(owner); }
        return fieldTypeName;
    }
    if (kindOf(t, target) == "UnaryExpr" && textOf(t, target, "op") == "*") {
        let ptr = inferExpr(s, childOf(t, target, "operand"));
        let element = pointerBase(ptr);
        if (element == "" || startsWith(ptr, "*const ")) { return reject(s, target, "Invalid assignment"); }
        return assignElement(s, id, element, op, value);
    }
    if (kindOf(t, target) != "Identifier") { return reject(s, target, "Unsupported assignment target"); }
    let expected = identifier(s, target, op != "=");
    if (sliceElement(expected) != "") { return reject(s, id, "Cannot rebind a borrowed slice"); }
    let decl = a.bindings.getOr(target, 0);
    if (decl == 0) { return ""; }
    if (kindOf(t, decl) == "Parameter") {
        let mode = borrowMode(t, childOf(t, decl, "type"));
        if (mode != "mut ref") { return reject(s, target, "Invalid assignment"); }
    }
    if (kindOf(t, decl) == "VarDecl" || kindOf(t, decl) == "MoveDecl") {
        let mode = borrowMode(t, childOf(t, decl, "type"));
        let init = childOf(t, decl, "initializer");
        if (kindOf(t, decl) == "MoveDecl") { init = childOf(t, decl, "value"); }
        if (mode == "ref" || (kindOf(t, init) == "UnaryExpr" && textOf(t, init, "op") == "ref")) {
            if (ownsUnit(a, s.unit)) { return reject(s, target, "ownership: cannot write through read-only access"); }
            return reject(s, target, "Invalid assignment");
        }
    }
    if (kindOf(t, decl) == "ConstDecl") { return reject(s, target, "Cannot assign to constant"); }
    let declared = annotation(t, decl, "type");
    if (kindOf(t, childOf(t, decl, "type")) == "ConstType") { return reject(s, target, "Cannot assign to read-only storage"); }
    let actual = inferExpected(s, value, expected);
    if (s.inference && op == "=" && declared != "_" && mentions(declared, "_") && actual != "") {
        if (!matchShape(makeTypeArgs(), declared, actual)) { return report(a, value, "Partial type mismatch"); }
        if (!s.checking && expected == "") { s.hints.put(decl, actual); expected = actual; }
    }
    if (op != "=") {
        if (expected == "Int64" && actual == "Int" && kindOf(t, value) == "IntLiteral") { actual = expected; }
        actual = binaryResult(s, id, op[0:len(op) - 1], expected, actual);
        if (actual == "") { return reject(s, id, "Invalid compound assignment"); }
    }
    if (annotation(t, decl, "type") == "_" && s.inference && !s.checking) {
        let joined = commonType(expected, actual, true);
        if (joined == "" && actual != "") {
            report(a, decl, "Cannot infer type: " + declName(t, decl));
        } else if (joined != "") { noteType(a, decl, joined); expected = joined; }
    }
    requireType(s, value, actual, expected, "Invalid assignment");
    checkCopied(s, value, expected);
    s.assigned.add(decl);
    noteType(a, target, expected);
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

@private func expressionType(s: Scope, id: Int, expected: String, initializerOwner: Int) -> String {
    let t = s.analysis.tree;
    let kind = kindOf(t, id);
    if (kind == "MatchExpr") {
        let subject = inferExpr(s, childOf(t, id, "subject"));
        if (!matchPatterns(s, id, subject)) { return ""; }
        let result = expected;
        let node = astNode(t, id);
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.field != "arms") { continue; }
            let expr = childOf(t, item.child, "result");
            let actual = inferExpected(conditionalScope(s), expr, result);
            if (result == "") { result = actual; }
            else if (s.inference && expected == "" && commonType(result, actual, true) != "") {
                result = commonType(result, actual, true);
            } else { requireType(s, expr, actual, result, "Match result type mismatch"); }
        }
        return result;
    }
    if (kind == "LambdaExpr") { return lambdaType(s, id, expected); }
    if (kind == "Identifier") { return identifier(s, id, true, expected); }
    if (kind == "IntLiteral") {
        let literal = astGet(t, id, "value");
        if (!fitsLiteral(literal.number, "Int")) { return "Int64"; }
        return "Int";
    }
    if (kind == "WideIntLiteral") { return "UInt64"; }
    if (kind == "BoolLiteral") { return "Bool"; }
    if (kind == "NullLiteral") {
        if (pointerBase(expected) != "" || familyName(expected) == "CFn") { return expected; }
        return reject(s, id, "Expected pointer type");
    }
    if (kind == "StringLiteral") { return "String"; }
    if (kind == "FloatLiteral") {
        if (expected == "Float32") { return expected; }
        return "Float";
    }
    if (kind == "NewExpr" && childOf(t, id, "dimensions") == 0) {
        let ty = annotation(t, id, "type");
        let record = recordFor(s, ty);
        let declared = kindOf(t, record);
        if (declared == "StructDecl" || declared == "RecordSpecialization") {
            let args = makeSymbols();
            let node = astNode(t, id);
            for (let i = 0; i < node.count; i++) {
                let item = astAt(t, id, i);
                if (item.field == "arguments") { args.push(item.child); }
            }
            if (checkRecordArgs(s, id, record, args) == "") { return ""; }
            s.analysis.bindings.put(id, record);
            return "*" + ty;
        }
        if (declared != "UnionDecl") {
            let init = childOf(t, id, "arguments");
            let extra = astGet(t, id, "arguments", 1);
            let record = recordFor(s, ty);
            if (record != 0) {
                let args = makeSymbols();
                let node = astNode(t, id);
                for (let i = 0; i < node.count; i++) {
                    let item = astAt(t, id, i);
                    if (item.field == "arguments") { args.push(item.child); }
                }
                checkRecordArgs(s, id, record, args);
                s.analysis.bindings.put(id, record);
                return "*" + ty;
            }
            if (init == 0 && (ty == "Int" || ty == "Bool" || ty == "Int64")) { return "*" + ty; }
            if (init == 0 || extra.child != 0 || !knownType(s, ty)) {
                return reject(s, id, "Expected single value allocation");
            }
            requireType(s, init, inferExpected(s, init, ty), ty, "Allocation type mismatch");
            return "*" + ty;
        }
        if (childOf(t, id, "dimensions") != 0) {
            return reject(s, id, "Expected single union allocation");
        }
        let result = unionInit(s, id, ty, childOf(t, id, "arguments"), astNode(t, id).count - 1);
        if (result == "") { return ""; }
        return "*" + ty;
    }
    if (kind == "ListNode") {
        let node = astNode(t, id);
        let element = arrayElement(expected);
        let fixed = element != "" && !heapArray(expected);
        let rectangular = false;
        if (fixed) {
            let shape = arrayShape(expected);
            let dims = axes(shape);
            let first = dims.getOr(0, "");
            if (first != toString(node.count)) {
                if (mentions(expected, "_")) { return reject(s, id, "Partial type mismatch"); }
                if (initializerOwner != 0) { return reject(s, initializerOwner, "Array length mismatch"); }
                return reject(s, id, "Array length mismatch");
            }
            rectangular = dims.size() > 1;
            if (rectangular) { element = "[" + element + ";" + shape[len(first) + 1:len(shape)] + "]"; }
        }
        if (element == "_") { element = ""; }
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (rectangular && kindOf(t, item.child) != "ListNode") { return reject(s, item.child, "Expected nested array"); }
            let actual = inferExpected(s, item.child, element, initializerOwner);
            if (sliceElement(actual) != "") { return reject(s, item.child, "Cannot store a borrowed slice in an owning value"); }
            if (element == "" || (mentions(element, "_") && matchShape(makeTypeArgs(), element, actual))) { element = actual; }
            else if (argumentCost(s, item.child, actual, element) < 0) {
                let joined = commonType(element, actual, s.inference);
                if (fixed || joined == "") { return reject(s, item.child, "Array element type mismatch"); }
                element = joined;
            }
        }
        if (element == "" || element == "Void") {
            return reject(s, id, "Cannot infer array element type");
        }
        if (rectangular) { return "[" + arrayElement(element) + ";" + arrayShape(expected) + "]"; }
        return "[" + element + ";" + toString(node.count) + "]";
    }
    if (kind == "SliceExpr") { return sliceType(s, id); }
    if (kind == "IndexExpr") { return indexType(s, id); }
    if (kind == "NewExpr" || kind == "NewRows") { return allocationType(s, id); }
    if (kind == "IfExpr") {
        let test = childOf(t, id, "condition");
        if (inferExpr(s, test) != "Bool") { return reject(s, test, "Expected Bool"); }
        let left = conditionalScope(s);
        let right = conditionalScope(s);
        let yes = inferExpected(left, childOf(t, id, "thenValue"), expected);
        let no = inferExpected(right, childOf(t, id, "elseValue"), expected);
        for (let i = 0; i < s.locals.size(); i++) {
            let decl = s.locals.getOr(i, 0);
            joinAssigned(s, decl, left.assigned, right.assigned, false, false);
        }
        let joined = commonType(yes, no, s.inference);
        if (joined == "") { return reject(s, id, "Incompatible branch types"); }
        return joined;
    }
    if (kind == "BlockExpr" || kind == "EffectExpr") {
        let blockId = childOf(t, id, "body");
        let body = astNode(t, blockId);
        let start = s.locals.size();
        for (let i = 0; i < body.count; i++) {
            let item = astAt(t, blockId, i);
            let stmt = item.child;
            if (kindOf(t, stmt) == "VarDecl") {
                let init = childOf(t, stmt, "initializer");
                if (childOf(t, stmt, "type") != 0) { resolveAnnotations(s, childOf(t, stmt, "type")); }
                let ty = annotation(t, stmt, "type");
                let actual = inferExpected(s, init, ty);
                if (ty == "") { ty = actual; }
                else { requireType(s, init, actual, ty, "Initializer mismatch"); }
                declareLocal(s, start, stmt, ty, true);
            } else if (kindOf(t, stmt) == "ExprStmt") {
                inferExpr(s, childOf(t, stmt, "expression"));
            } else if (kindOf(t, stmt) == "DeferStmt" && kindOf(t, childOf(t, stmt, "action")) == "DeleteStmt") {
                let target = childOf(t, childOf(t, stmt, "action"), "target");
                if (pointerBase(inferExpr(s, target)) == "") { reject(s, stmt, "Expected pointer for delete"); }
            } else { reject(s, stmt, "Unsupported statement in value block"); }
        }
        let tail = childOf(t, id, "result");
        let result = "Void";
        if (kind == "BlockExpr") { result = inferExpected(s, tail, expected); }
        // A value block passes its contextual integer type to the final
        // literal, including each arm of a conditional expression.
        if (kindOf(t, tail) == "IntLiteral" && argumentCost(s, tail, result, expected) == 1) {
            result = expected;
            noteType(s.analysis, tail, result);
        }
        while (s.locals.size() > start) {
            let index = s.locals.size() - 1;
            s.assigned.erase(s.locals.getOr(index, 0));
            s.locals.removeAt(index);
        }
        return result;
    }
    if (kind == "MemberExpr") {
        let object = childOf(t, id, "object");
        let name = textOf(t, object, "name");
        let decl = recordFor(s, name);
        if (kindOf(t, object) == "Identifier" && localId(s, name, 0) == 0 && kindOf(t, decl) == "EnumDecl") {
            let key = textOf(t, childOf(t, id, "member"), "name");
            let node = astNode(t, decl);
            for (let i = 0; i < node.count; i++) {
                let item = astAt(t, decl, i);
                if (item.field == "variants" && declName(t, item.child) == key) {
                    s.analysis.bindings.put(id, item.child);
                    return name;
                }
            }
            return reject(s, id, "Unknown enum variant: " + key);
        }
        let member = childOf(t, id, "member");
        if (kindOf(t, object) == "IndexExpr" && textOf(t, member, "name") == "offset") {
            let fields = childOf(t, object, "object");
            let index = childOf(t, object, "indices");
            if (callName(t, childOf(t, fields, "callee")) == "fields" && kindOf(t, index) == "IntLiteral" && astNode(t, object).count == 2) {
                let ty = typeOperand(s, singleArgument(t, fields));
                let n = astGet(t, index, "value").number;
                if (!fitsLiteral(n, "Int")) { return reject(s, index, "Invalid field index"); }
                let shape = nativeLayout(s, ty, Int(n));
                if (shape.offset < 0) { return reject(s, index, "Field index out of bounds"); }
                return layoutNumber(s, id, shape.offset);
            }
        }
        if (kindOf(t, object) == "Identifier" && localId(s, name, 0) == 0) {
            let path = callName(t, id);
            let candidates = matchingFunctions(s, path);
            for (let i = 0; i < candidates.size(); i++) {
                if (matchesFunction(s, candidates.getOr(i, 0), path)) {
                    return functionReference(s, id, path, expected);
                }
            }
        }
        let slot = partialField(s, id);
        if (slot != 0 && s.assigned.contains(slot)) { return s.analysis.types.getOr(id, ""); }
        let owner = inferExpr(s, object);
        if (pointerBase(owner) != "") { owner = pointerBase(owner); }
        if (objectKind(kindOf(t, recordFor(s, owner))) && textOf(t, childOf(t, id, "object"), "name") != "self") {
            return reject(s, member, "Unknown field: " + owner + "." + textOf(t, member, "name"));
        }
        return fieldType(s, member, owner, textOf(t, member, "name"));
    }
    if (kind == "CallExpr") { return callType(s, id, expected); }
    if (kind == "AssignExpr") { return assignment(s, id); }
    let op = textOf(t, id, "op");
    if (kind == "BinaryExpr") {
        let left = childOf(t, id, "left");
        let right = childOf(t, id, "right");
        if ((op == "==" || op == "!=") && typeOperand(s, left) != "" && typeOperand(s, right) != "") {
            let x = typeOperand(s, left);
            let y = typeOperand(s, right);
            noteType(s.analysis, left, "Type");
            noteType(s.analysis, right, "Type");
            if (s.checking && !s.arguments.contains(x) && !s.arguments.contains(y)) {
                let bit = Int64(0);
                if ((x == y) == (op == "==")) { bit = Int64(1); }
                s.analysis.names.numbers.put(id, bit);
            }
            return "Bool";
        }
        let x = "";
        let y = "";
        if (kindOf(t, left) == "NullLiteral") {
            y = inferExpr(s, right);
            x = inferExpected(s, left, y);
        } else {
            x = inferExpr(s, left);
        }
        let rhs = s;
        if (op == "&&" || op == "||") {
            let always = false;
            if (kindOf(t, left) == "BoolLiteral") {
                let v = astGet(t, left, "value");
                always = (op == "&&" && v.number != Int64(0)) || (op == "||" && v.number == Int64(0));
            }
            if (!always) { rhs = conditionalScope(s); }
        }
        if (y == "") {
            if (kindOf(t, right) == "NullLiteral") { y = inferExpected(rhs, right, x); }
            else { y = inferExpr(rhs, right); }
        }
        if ((kindOf(t, left) == "IntLiteral" || (kindOf(t, left) == "UnaryExpr" && textOf(t, left, "op") == "-" &&
            kindOf(t, childOf(t, left, "operand")) == "IntLiteral")) && argumentCost(s, left, x, y) == 1) { x = y; }
        if ((kindOf(t, right) == "IntLiteral" || (kindOf(t, right) == "UnaryExpr" && textOf(t, right, "op") == "-" &&
            kindOf(t, childOf(t, right, "operand")) == "IntLiteral")) && argumentCost(s, right, y, x) == 1) { y = x; }
        if (x == "Type" && y == "Type" && (op == "&" || op == "|" || op == "-")) { return "Type"; }
        if (x == "$IRScalar" && y == "$IRScalar") {
            if (op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=") { return "Bool"; }
            if (op == "+" || op == "-" || op == "*" || op == "/" || op == "%") { return "$IRScalar"; }
        }
        if (x == "$IRScalar" && scalarType(y)) { x = y; }
        if (y == "$IRScalar" && scalarType(x)) { y = x; }
        let result = binaryResult(s, id, op, x, y);
        if (result == "") {
            if (x == y && numericWidth(x) == 0 && !floating(x) && x != "String") {
                return reject(s, id, "Expected equal numeric types after conversion");
            }
            return reject(s, id, "Invalid operands for " + op + ": " + x + ", " + y);
        }
        return result;
    }
    if (kind == "UnaryExpr" || kind == "PostfixExpr") {
        let operand = childOf(t, id, "operand");
        let hint = "";
        if ((op == "-" || op == "+") && expected == "Float32") { hint = expected; }
        let ty = inferExpected(s, operand, hint);
        if (ty == "$IRScalar" && op == "!") { return "Bool"; }
        if (ty == "$IRScalar" && op == "-") { return ty; }
        if (op == "join" && ty == "$ThreadJob") { return "Int"; }
        if (op == "~" && ty == "Type") { return "Type"; }
        if (op == "&" && (sliceElement(ty) != "" || (kindOf(t, operand) == "IndexExpr" &&
            sliceElement(s.analysis.types.getOr(childOf(t, operand, "object"), "")) != ""))) {
            return reject(s, id, "Cannot take a raw address through a borrowed slice");
        }
        if (op == "*" && pointerBase(ty) != "") { return pointerBase(ty); }
        if (op == "&" && kindOf(t, operand) == "IndexExpr" && ty != "") {
            let owner = s.analysis.types.getOr(childOf(t, operand, "object"), "");
            if (arrayElement(owner) != "" || pointerBase(owner) != "") {
                if (writableIndex(s, operand)) { return "*" + ty; }
                return "*const " + ty;
            }
        }
        if (op == "&" && kindOf(t, operand) == "MemberExpr" && ty != "") {
            let root = operand;
            let readonly = false;
            let indexed = false;
            while (kindOf(t, root) == "MemberExpr" || kindOf(t, root) == "IndexExpr") {
                if (kindOf(t, root) == "MemberExpr") {
                    let field = s.analysis.bindings.getOr(childOf(t, root, "member"), 0);
                    if (field == 0 || kindOf(t, childOf(t, field, "type")) == "ConstType") { readonly = true; }
                } else {
                    indexed = true;
                    let owner = s.analysis.types.getOr(childOf(t, root, "object"), "");
                    if (sliceElement(owner) != "") {
                        return reject(s, id, "Cannot take a raw address through a borrowed slice");
                    }
                    if (!writableIndex(s, root)) { readonly = true; }
                }
                root = childOf(t, root, "object");
            }
            let base = s.analysis.types.getOr(root, "");
            let decl = s.analysis.bindings.getOr(root, 0);
            if (!readonly && !startsWith(base, "*const ") && (pointerBase(base) != "" || indexed ||
                ((kindOf(t, decl) == "VarDecl" || kindOf(t, decl) == "MoveDecl") &&
                 kindOf(t, childOf(t, decl, "type")) != "ConstType"))) {
                return "*" + ty;
            }
            return "*const " + ty;
        }
        if (op == "&" && kindOf(t, operand) == "Identifier" && ty != "") {
            let decl = s.analysis.bindings.getOr(operand, 0);
            if (kindOf(t, decl) == "VarDecl" && kindOf(t, childOf(t, decl, "type")) != "ConstType") { return "*" + ty; }
            return "*const " + ty;
        }
        if (op == "ref" || op == "mut ref") {
            if (!ownsUnit(s.analysis, s.unit) && s.checking) { return reject(s, id, "Borrow requires import ownership"); }
            if (ty == "") { return ""; }
            return ty;
        }
        if (op == "!" && ty == "Bool") { return ty; }
        if ((op == "++" || op == "--") && pointerBase(ty) != "" && pointerBase(ty) != "Void") {
            let decl = s.analysis.bindings.getOr(operand, 0);
            if (kindOf(t, operand) == "Identifier" && kindOf(t, decl) == "VarDecl" &&
                kindOf(t, childOf(t, decl, "type")) != "ConstType") { return ty; }
        }
        if (numericWidth(ty) > 0) {
            if (op == "-" || op == "+" || (op == "~" && !floating(ty))) { return ty; }
            if (op == "++" || op == "--") {
                if (kindOf(t, operand) == "IndexExpr" &&
                    sliceElement(s.analysis.types.getOr(childOf(t, operand, "object"), "")) != "") {
                    if (writableIndex(s, operand)) { return ty; }
                    return reject(s, id, "Invalid assignment");
                }
                let root = operand;
                while (kindOf(t, root) == "MemberExpr" || kindOf(t, root) == "IndexExpr") {
                    if (kindOf(t, root) == "MemberExpr") {
                        let field = s.analysis.bindings.getOr(childOf(t, root, "member"), 0);
                        if (field == 0 || kindOf(t, childOf(t, field, "type")) == "ConstType") { return reject(s, id, "Invalid field assignment"); }
                    } else if (arrayElement(s.analysis.types.getOr(childOf(t, root, "object"), "")) == "") {
                        return reject(s, id, "Invalid assignment");
                    }
                    root = childOf(t, root, "object");
                }
                let decl = s.analysis.bindings.getOr(root, 0);
                if (kind == "PostfixExpr" && kindOf(t, decl) == "OOClassDecl" && root != operand) { return ty; }
                let rootType = s.analysis.types.getOr(root, "");
                if (kindOf(t, decl) == "Parameter" && pointerBase(rootType) != "" && !startsWith(rootType, "*const ")) { return ty; }
                if ((kindOf(t, decl) == "VarDecl" || kindOf(t, decl) == "MoveDecl") &&
                    kindOf(t, childOf(t, decl, "type")) != "ConstType") { return ty; }
            }
        }
        if (ty != "" && kind == "UnaryExpr") {
            let selected = operatorResult(s, id, op, ty, "");
            if (selected != "") { return selected; }
        }
        return reject(s, id, "Invalid operand for " + op);
    }
    return reject(s, id, "Unsupported expression: " + kind);
}

@private func stageExpression(s: Scope, site: Int, arg: Int, ty: String) -> Void {
    let a = s.analysis;
    let fn = a.bindings.getOr(childOf(a.tree, arg, "callee"), 0);
    if (kindOf(a.tree, fn) == "FunctionDecl" && !a.names.metadata.contains(fn) && !hasModifier(a.tree, fn, "runtime") &&
        (ty == "Int" || ty == "Bool" || startsWith(ty, "Fn(") || arrayElement(ty) != "" || recordFor(s, ty) != 0)) {
        // --check runs before TypedIR construction. Reject explicit reads
        // of runtime parameters here as well as at the frame boundary.
        let call = astNode(a.tree, arg);
        for (let i = 0; i < call.count; i++) {
            let item = astAt(a.tree, arg, i);
            if (item.field != "arguments") { continue; }
            let decl = a.bindings.getOr(item.child, 0);
            if (kindOf(a.tree, decl) == "Parameter" && !hasModifier(a.tree, decl, "comptime") &&
                annotation(a.tree, decl, "type") != "Type" && !a.meta.folded.contains(item.child)) {
                reject(s, item.child, "Compile-time evaluation: cannot access runtime storage");
                return;
            }
        }
        a.meta.ir.evaluations.put(site, arg);
        return;
    }
    checkConstant(s, arg);
    if (a.meta.folded.contains(arg)) { a.meta.folded.put(site, a.meta.folded.getOr(arg, RuleValue("", "", 0))); }
}

func inferExpr(s: Scope, id: Int) -> String {
    return inferExpected(s, id, "");
}

func inferExpected(s: Scope, id: Int, expected: String, initializerOwner: Int = 0) -> String {
    let result = "";
    let nodeKind = kindOf(s.analysis.tree, id);
    if (nodeKind == "SpliceExpr") {
        let arg = childOf(s.analysis.tree, id, "expression");
        result = inferExpr(s, arg);
        if (s.checking && result != "") {
            stageExpression(s, id, arg, result);
        }
    }
    if (nodeKind == "CallExpr" || ((nodeKind == "MemberExpr" || nodeKind == "IndexExpr") && s.analysis.meta.ir.nodes.size() > 0)) {
        result = builderType(s, inferExpr, id);
    }
    if (result == "") { result = expressionType(s, id, expected, initializerOwner); }
    if (sliceElement(result) != "") {
        let kind = kindOf(s.analysis.tree, id);
        if (kind == "IfExpr" || kind == "MatchExpr" || kind == "BlockExpr") {
            return reject(s, id, "Cannot store a borrowed slice in an owning value");
        }
    }
    noteType(s.analysis, id, result);
    return result;
}

// A partial Fn annotation can supply evidence from either side of the arrow.
@private func functionReference(s: Scope, id: Int, name: String, expected: String) -> String {
    let a = s.analysis;
    let t = a.tree;
    let target = expected;
    // Argument prepass infers function names without a formal type. Keep the
    // C pointer selected by the call so the next pass does not widen it to Fn.
    if (target == "" && familyName(a.types.getOr(id, "")) == "CFn") {
        target = a.types.getOr(id, "");
    }
    let found = false;
    let tied = false;
    let selected = 0;
    let result = "";
    let instance = makeTypeArgs();
    let references = matchingFunctions(s, name);
    for (let i = 0; i < references.size(); i++) {
        let fn = references.getOr(i, 0);
        if (clonedFunction(a, fn) || !matchesFunction(s, fn, name)) { continue; }
        found = true;
        let params = parameters(t, fn);
        let parts = makeTypeParts();
        let bound = makeTypeArgs();
        for (let j = 0; j < params.size(); j++) {
            let p = params.getOr(j, 0);
            let ty = signatureType(a, p, "type");
            if (ty == "Type" && !a.names.metadata.contains(fn)) { bound.put(declName(t, p), ""); }
            else { parts.push(ty); }
        }
        parts.push(signatureType(a, fn, "result"));
        let signature = appliedName(parts, "Fn");
        if (familyName(target) == "CFn") {
            if (hasModifier(t, fn, "$variadic")) { continue; }
            signature = appliedName(parts, "CFn");
        }
        if (target != "" && !matchShape(bound, signature, target)) { continue; }
        let valid = true;
        for (let j = 0; j < params.size(); j++) {
            let p = params.getOr(j, 0);
            if (a.names.metadata.contains(fn) || annotation(t, p, "type") != "Type") { continue; }
            let ty = bound.getOr(declName(t, p), "");
            let constraint = testConstraint(s, p, ty);
            if (ty == "" || !constraint.matches) { valid = false; break; }
        }
        if (!valid || !guardsMatch(s, params, bound)) { continue; }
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

specialize MatchKeys = std.Set(Int64);

@private func scalarPattern(s: Scope, pattern: Int, subject: String, seen: MatchKeys) -> Bool {
    let t = s.analysis.tree;
    let literal = pattern;
    if (kindOf(t, pattern) == "UnaryExpr" && textOf(t, pattern, "op") == "-") {
        literal = childOf(t, pattern, "operand");
    }
    let kind = kindOf(t, literal);
    if (kind != "IntLiteral" && (kind != "BoolLiteral" || literal != pattern)) {
        reject(s, pattern, "Expected constant match pattern"); return false;
    }
    let number = astGet(t, literal, "value").number;
    let valid = subject == "Bool";
    if (kind == "IntLiteral") {
        valid = fitsLiteral(number, subject);
        if (literal != pattern && number > Int64(0)) {
            // The most negative signed integer has no positive counterpart.
            valid = !unsignedInteger(subject) && fitsLiteral(number - Int64(1), subject);
            number = -number;
        }
    }
    if (!valid) { reject(s, pattern, "Match pattern type mismatch"); return false; }
    if (!seen.add(number)) { reject(s, pattern, "Duplicate match pattern"); return false; }
    if (s.checking) {
        noteType(s.analysis, literal, subject);
        noteType(s.analysis, pattern, subject);
    }
    return true;
}

func matchPatterns(s: Scope, id: Int, subject: String) -> Bool {
    let a = s.analysis;
    let t = a.tree;
    let decl = recordFor(s, subject);
    let scalar = subject == "Bool" || (numericWidth(subject) > 0 && !floating(subject));
    if (!scalar && kindOf(t, decl) != "EnumDecl") {
        reject(s, id, "Expected enum, Bool or integer match subject"); return false;
    }
    let keys = makeMatchKeys();
    let seen = makeAssigned();
    let wildcard = false;
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field != "arms") { continue; }
        let pattern = childOf(t, item.child, "pattern");
        if (wildcard) { reject(s, pattern, "Unreachable match arm"); return false; }
        if (kindOf(t, pattern) == "Identifier" && textOf(t, pattern, "name") == "_") {
            wildcard = true;
            continue;
        }
        if (scalar) {
            if (!scalarPattern(s, pattern, subject, keys)) { return false; }
            continue;
        }
        let ty = inferExpr(conditionalScope(s), pattern);
        let variant = a.bindings.getOr(pattern, 0);
        if (ty != subject || kindOf(t, variant) != "EnumCase") { reject(s, pattern, "Expected enum pattern: " + subject); return false; }
        if (seen.contains(variant)) { reject(s, pattern, "Duplicate match pattern"); return false; }
        seen.add(variant);
    }
    if (scalar) {
        if (!wildcard && (subject != "Bool" || keys.size() != 2)) {
            reject(s, id, "Non-exhaustive match, add a wildcard"); return false;
        }
        return true;
    }
    let variants = astNode(t, decl);
    for (let i = 0; i < variants.count && !wildcard; i++) {
        let item = astAt(t, decl, i);
        if (item.field == "variants" && !seen.contains(item.child)) {
            reject(s, id, "Non-exhaustive match, missing " + declName(t, item.child)); return false;
        }
    }
    return true;
}

@private func unionInit(s: Scope, id: Int, name: String, arg: Int, count: Int) -> String {
    let t = s.analysis.tree;
    if (count != 1 || kindOf(t, arg) != "NamedArg") { return reject(s, id, "Union requires exactly one named field"); }
    let ty = fieldType(s, arg, name, textOf(t, arg, "name"));
    let value = childOf(t, arg, "value");
    let actual = inferExpected(s, value, ty);
    requireType(s, value, actual, ty, "Field type mismatch");
    return name;
}

@private func layoutNumber(s: Scope, id: Int, value: Int) -> String {
    if (value < 0) { return reject(s, id, "Invalid layout query"); }
    if (s.checking) { s.analysis.names.numbers.put(id, Int64(value)); }
    return "Int";
}

@private func singleArgument(t: AstTree, id: Int) -> Int {
    if (kindOf(t, id) != "CallExpr" || astNode(t, id).count != 2) { return 0; }
    return childOf(t, id, "arguments");
}
