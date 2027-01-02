import compiler.sema.Shapes;
import compiler.ast.Tree;
import compiler.sema.Expressions;
import compiler.sema.Model;
import compiler.sema.Types;
import std.strings;

// Locals are keyed by declaration ID. Branches share type constraints,
// but copy the set of variables definitely written on entry.
@private func nested(s: Scope, assigned: Assigned, inference: Bool, loops: Int) -> Scope {
    return Scope(s.analysis, s.unit, s.visible, s.locals, assigned, s.result, inference, s.checking, loops, s.arguments, s.hints);
}

@private func local(s: Scope, id: Int, start: Int) -> Void {
    let a = s.analysis;
    let t = a.tree;
    let init = childOf(t, id, "initializer");
    let declared = substitute(s, annotation(t, id, "type"));
    let typeId = childOf(t, id, "type");
    if (kindOf(t, typeId) == "ConstType") { declared = substitute(s, annotation(t, typeId, "base")); }
    let actual = "";
    let hint = declared;
    if (s.inference && (declared == "" || mentions(declared, "_"))) {
        hint = s.hints.getOr(id, declared);
    }
    if (init != 0) { actual = inferExpected(s, init, hint); }
    let ty = declared;
    if (declared == "") { ty = actual; }
    else if (declared == "_" && s.inference) {
        ty = a.types.getOr(id, "");
        if (!s.checking) {
            let joined = commonType(ty, actual, true);
            if (joined == "" && actual != "") { report(a, id, "Cannot infer type: " + declName(t, id)); }
            ty = joined;
        }
    } else if (s.inference && mentions(ty, "_")) {
        if (init == 0) { actual = s.hints.getOr(id, ""); }
        else if (!matchShape(makeTypeArgs(), ty, actual)) { reject(s, id, "Partial type mismatch"); }
        ty = actual;
    } else if (!knownType(s, ty)) {
        reject(s, childOf(t, id, "type"), "Unknown type: " + ty);
    }
    if (ty == "" || ty == "Void") { reject(s, id, "Cannot infer type: " + declName(t, id)); }
    if (init != 0) { requireType(s, init, actual, ty, "Initializer mismatch"); }
    declareLocal(s, start, id, ty, init != 0);
}

@private func condition(s: Scope, id: Int) -> Void {
    if (inferExpr(s, id) != "Bool") { reject(s, id, "Expected Bool"); }
}

@private func popLocals(s: Scope, start: Int) -> Void {
    while (s.locals.size() > start) {
        let index = s.locals.size() - 1;
        s.assigned.erase(s.locals.getOr(index, 0));
        s.locals.removeAt(index);
    }
}

@private func branch(s: Scope, id: Int) -> Bool {
    let t = s.analysis.tree;
    let test = childOf(t, id, "condition");
    condition(s, test);
    return alternatives(s, test, childOf(t, id, "thenBranch"), childOf(t, id, "elseBranch"));
}

@private func booleanMatch(s: Scope, id: Int) -> Bool {
    let t = s.analysis.tree;
    let test = childOf(t, id, "subject");
    condition(s, test);
    let yes = 0;
    let no = 0;
    let wildcard = false;
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let arm = astAt(t, id, i);
        if (arm.field != "arms") { continue; }
        let pattern = childOf(t, arm.child, "pattern");
        let body = childOf(t, arm.child, "body");
        if (wildcard) { reject(s, pattern, "Unreachable match arm"); return false; }
        if (kindOf(t, pattern) == "Identifier" && textOf(t, pattern, "name") == "_") {
            wildcard = true;
            if (yes == 0) { yes = body; }
            if (no == 0) { no = body; }
        } else if (kindOf(t, pattern) == "BoolLiteral") {
            let value = astGet(t, pattern, "value");
            if (value.number == Int64(0) && no == 0) { no = body; }
            else if (value.number != Int64(0) && yes == 0) { yes = body; }
            else { reject(s, pattern, "Duplicate match pattern"); return false; }
        } else { reject(s, pattern, "Expected Bool pattern"); return false; }
    }
    if (yes == 0 || no == 0) { reject(s, id, "Non-exhaustive match, add a wildcard"); return false; }
    if (yes == no) { return statement(s, yes, s.locals.size()); }
    return alternatives(s, test, yes, no);
}

// Only paths reaching the join contribute to definite assignment.
@private func alternatives(s: Scope, test: Int, first: Int, other: Int) -> Bool {
    let t = s.analysis.tree;
    let yes = s.assigned.clone();
    let no = s.assigned.clone();
    let left = nested(s, yes, s.inference, s.loops);
    let right = nested(s, no, s.inference, s.loops);
    let control = s.analysis.stages.ir.control;
    control.push(test);
    let thenStops = statement(left, first, s.locals.size());
    let elseStops = false;
    if (other != 0) { elseStops = statement(right, other, s.locals.size()); }
    control.removeAt(control.size() - 1);
    if (kindOf(t, test) == "BoolLiteral") {
        let value = astGet(t, test, "value");
        if (value.number == Int64(0)) { thenStops = true; } else { elseStops = true; }
    }
    for (let i = 0; i < s.locals.size(); i++) {
        let decl = s.locals.getOr(i, 0);
        if ((thenStops || yes.contains(decl)) && (elseStops || no.contains(decl))) { s.assigned.add(decl); }
    }
    return thenStops && elseStops;
}

@private func statement(s: Scope, id: Int, start: Int) -> Bool {
    let t = s.analysis.tree;
    let kind = kindOf(t, id);
    if (kind == "Block") { return block(s, id, s.locals.size()); }
    if (kind == "VarDecl" || kind == "ConstDecl") { local(s, id, start); return false; }
    if (kind == "DeferStmt") {
        let action = childOf(t, id, "action");
        if (kindOf(t, action) != "ExprStmt") { reject(s, id, "Expected deferred expression"); return false; }
        let delayed = nested(s, s.assigned.clone(), s.inference, s.loops);
        let control = s.analysis.stages.ir.control;
        control.push(id);
        let result = inferExpr(delayed, childOf(t, action, "expression"));
        if (result != "Void") { reject(s, id, "defer requires a Void action"); }
        control.removeAt(control.size() - 1);
        return false;
    }
    if (kind == "ExprStmt") { inferExpr(s, childOf(t, id, "expression")); return false; }
    if (kind == "ReturnStmt") {
        let value = childOf(t, id, "value");
        if (value == 0) {
            if (s.result != "Void") { reject(s, id, "Return type mismatch: expected " + s.result); }
        } else {
            let actual = inferExpected(s, value, s.result);
            requireType(s, value, actual, s.result, "Return type mismatch");
        }
        return true;
    }
    if (kind == "ForEachStmt") {
        if (!s.checking) { return false; }
        let range = childOf(t, id, "iterable");
        let typeArg = childOf(t, range, "arguments");
        let record = recordFor(s, substitute(s, callName(t, typeArg)));
        if (callName(t, childOf(t, range, "callee")) != "fields" || record == 0) {
            reject(s, id, "Expected fields of a known record");
            return false;
        }
        let layout = childOf(t, record, "body");
        let fields = astNode(t, layout);
        let base = s.locals.size();
        declareLocal(s, base, id, "Field", true);
        let bindings = s.analysis.stages.ir.fieldBindings;
        for (let i = 0; i < fields.count && s.analysis.issues.size() == 0; i++) {
            let item = astAt(t, layout, i);
            bindings.put(id, item.child);
            statement(s, childOf(t, id, "body"), base + 1);
        }
        bindings.erase(id);
        popLocals(s, base);
        return false;
    }
    if (kind == "MatchStmt") { return booleanMatch(s, id); }
    if (kind == "IfStmt") { return branch(s, id); }
    if (kind == "WhileStmt" || kind == "ForStmt") {
        let base = s.locals.size();
        if (kind == "ForStmt") { statement(s, childOf(t, id, "init"), base); }
        condition(s, childOf(t, id, "condition"));
        let body = nested(s, s.assigned.clone(), s.inference, s.loops + 1);
        let control = s.analysis.stages.ir.control;
        control.push(id);
        statement(body, childOf(t, id, "body"), s.locals.size());
        control.removeAt(control.size() - 1);
        if (kind == "ForStmt") { inferExpr(body, childOf(t, id, "step")); }
        popLocals(s, base);
        return false;
    }
    if (kind == "BreakStmt" || kind == "ContinueStmt") {
        if (s.loops == 0) { reject(s, id, "Loop control outside loop"); }
        return true;
    }
    reject(s, id, "Unsupported statement: " + kind);
    return false;
}

@private func block(s: Scope, id: Int, start: Int) -> Bool {
    let t = s.analysis.tree;
    let node = astNode(t, id);
    let inference = s.inference;
    let stops = false;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        let stmt = item.child;
        if (kindOf(t, stmt) == "ImportDecl") {
            if (textOf(t, stmt, "path") == "inference") { inference = true; }
            else { reject(s, stmt, "Unsupported local import"); }
            continue;
        }
        let current = nested(s, s.assigned, inference, s.loops);
        let done = statement(current, stmt, start);
        if (done) { stops = true; }
    }
    popLocals(s, start);
    return stops;
}

@private func visitFunction(s: Scope, fn: Int) -> Void {
    let a = s.analysis;
    let t = a.tree;
    let params = parameters(t, fn);
    if (!knownType(s, s.result)) { reject(s, fn, "Unknown type: " + s.result); }
    let optional = false;
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        let ty = substitute(s, annotation(t, param, "type"));
        if (ty == "Type") { continue; }
        if (ty == "Void" || !knownType(s, ty)) { reject(s, param, "Unknown type: " + ty); }
        let init = childOf(t, param, "defaultValue");
        if (init != 0) {
            optional = true;
            let actual = inferExpr(s, init);
            requireType(s, init, actual, ty, "Default value mismatch");
        } else if (optional) { reject(s, param, "Required parameter after default"); }
        declareLocal(s, 0, param, ty, true);
    }
    let body = childOf(t, fn, "body");
    if (body != 0 && !block(s, body, 0) && s.result != "Void") {
        reject(s, fn, "missing return in " + declName(t, fn));
    }
}

// Widen holes until all assignment constraints stabilize. Only the final
// walk emits use-before-write and conversion errors, in source order.
@private func checkFunction(a: Analysis, fn: Int, visible: Assigned, inference: Bool, actual: TypeArgs) -> Void {
    let t = a.tree;
    let params = parameters(t, fn);
    if (hasModifier(t, fn, "comptime") && hasModifier(t, fn, "runtime")) {
        report(a, fn, "Conflicting stages @runtime and @comptime");
        return;
    }
    // Reflected predicates are validated at the constraint use site.
    if (hasModifier(t, fn, "comptime") && params.size() > 0 &&
        annotation(t, params.getOr(0, 0), "type") == "Type" && annotation(t, fn, "result") == "Bool") { return; }
    let generic = false;
    let result = annotation(t, fn, "result");
    if (actual.size() == 0) {
        let seen = makeTypeArgs();
        for (let i = 0; i < params.size(); i++) {
            let param = params.getOr(i, 0);
            if (annotation(t, param, "type") != "Type") { continue; }
            generic = true;
            let key = declName(t, param);
            if (seen.contains(key)) { report(a, param, "Duplicate type parameter: " + key); return; }
            seen.put(key, key);
            let used = mentions(result, key, false);
            for (let j = 0; j < params.size(); j++) {
                if (mentions(annotation(t, params.getOr(j, 0), "type"), key, false)) { used = true; }
            }
            if (!used) { report(a, fn, "Cannot infer unused type parameter: " + key); return; }
        }
        if (generic) {
            if (inference) { a.policies.add(fn); }
            return;
        }
    }
    result = applyTypes(actual, result);
    let unit = fileOf(t, fn);
    // Evidence belongs to one specialization, even when AST IDs are shared.
    let hints = makeNodeTypes();
    let checking = false;
    for (let pass = 0; pass <= t.nodes.size() + 1; pass++) {
        let prior = a.types.clone();
        let oldHints = hints.clone();
        let s = Scope(a, unit, visible, makeSymbols(), makeAssigned(), result, inference, checking, 0, actual, hints);
        visitFunction(s, fn);
        if (checking || a.issues.size() > 0) { return; }
        checking = prior.size() == a.types.size() && oldHints.size() == hints.size();
        for (let i = 0; checking && i < hints.size(); i++) {
            let key = hints.keyOr(i, 0);
            if (oldHints.getOr(key, "") != hints.getOr(key, "")) { checking = false; }
        }
        for (let i = 0; checking && i < prior.size(); i++) {
            let key = prior.keyOr(i, 0);
            if (prior.getOr(key, "") != a.types.getOr(key, "")) { checking = false; }
        }
    }
    report(a, fn, "Type inference did not converge");
}

@private func checkRecord(s: Scope, id: Int) -> Void {
    let t = s.analysis.tree;
    let body = childOf(t, id, "body");
    let node = astNode(t, body);
    let params = parameters(t, id);
    let placeholders = makeTypeArgs();
    for (let i = 0; i < params.size(); i++) {
        let key = textOf(t, params.getOr(i, 0), "name");
        if (placeholders.contains(key)) { reject(s, id, "Duplicate type parameter: " + key); return; }
        placeholders.put(key, key);
    }
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, body, i);
        let field = item.child;
        if (kindOf(t, field) != "VarDecl" || childOf(t, field, "initializer") != 0) {
            reject(s, field, "Unsupported record member");
            return;
        }
        let name = declName(t, field);
        for (let j = 0; j < i; j++) {
            let prev = astAt(t, body, j);
            if (declName(t, prev.child) == name) {
                reject(s, id, "Duplicate field: " + declName(t, id) + "." + name);
                return;
            }
        }
        let ty = annotation(t, field, "type");
        if (ty == "Void" || !knownPattern(s, ty, placeholders)) {
            reject(s, field, "Unknown type: " + ty);
            return;
        }
        s.analysis.types.put(field, ty);
    }
}

@private func registerDrop(a: Analysis, root: Int, id: Int) -> Void {
    let t = a.tree;
    let priority = astGet(t, id, "priority");
    if (declName(t, id) == "" || textOf(t, childOf(t, id, "event"), "name") != "onScopeExit" ||
        textOf(t, childOf(t, id, "policy"), "name") != "exclusive" || priority.number != Int64(0)) {
        report(a, id, "Expected onScopeExit(exclusive, 0)");
        return;
    }
    let node = astNode(t, root);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, root, i);
        let fn = item.child;
        if (kindOf(t, fn) != "FunctionDecl" || !hasModifier(t, fn, declName(t, id))) { continue; }
        let params = parameters(t, fn);
        let ty = annotation(t, params.getOr(0, 0), "type");
        let record = false;
        for (let j = 0; j < a.records.size(); j++) {
            if (declName(t, a.records.getOr(j, 0)) == ty) { record = true; }
        }
        if (params.size() != 1 || !record || annotation(t, fn, "result") != "Void" ||
            hasModifier(t, fn, "comptime") || childOf(t, fn, "body") == 0) {
            report(a, fn, "Expected a runtime scope exit hook taking one record and returning Void");
            return;
        }
        if (a.stages.drops.getOr(ty, 0) != 0) { report(a, fn, "Duplicate exclusive scope exit hook"); return; }
        a.stages.drops.put(ty, fn);
    }
}

func checkUnit(a: Analysis, root: Int, visible: Assigned, inherited: Bool = false) -> Void {
    let t = a.tree;
    a.imports.put(fileOf(t, root), visible);
    let node = astNode(t, root);
    let inference = inherited;
    let globals = makeSymbols();
    let ready = makeAssigned();
    // Check file-level data before any function uses it.
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, root, i);
        let id = item.child;
        let kind = kindOf(t, id);
        let s = Scope(a, fileOf(t, root), visible, globals, ready, "", inference, true, 0, makeTypeArgs(), makeNodeTypes());
        if (kind == "ImportDecl" && textOf(t, id, "path") == "inference") { inference = true; }
        if (kind == "LifecycleDecl") { registerDrop(a, root, id); }
        if (kind == "ConstDecl") { local(s, id, 0); }
        if (kind == "StructDecl" || kind == "GenericStructDecl") { checkRecord(s, id); }
        if (a.issues.size() > 0) { return; }
    }
    markContainers(a);
    inference = inherited;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, root, i);
        let id = item.child;
        let kind = kindOf(t, id);
        if (kind == "ImportDecl") {
            if (textOf(t, id, "path") == "inference") { inference = true; }
        } else if (kind == "FunctionDecl") { checkFunction(a, id, visible, inference, makeTypeArgs()); }
        else if (kind == "NamespaceDecl") { checkUnit(a, childOf(t, id, "body"), visible, inference); }
        else if (kind != "LifecycleDecl" && kind != "StructDecl" && kind != "GenericStructDecl" && kind != "ConstDecl") { report(a, id, "Unsupported top-level declaration: " + kind); }
        if (a.issues.size() > 0) { return; }
    }
}

// Check each demanded specialization once in the declaring module's scope.
// Nested generic calls may append work, including recursive references.
func checkInstances(a: Analysis) -> Void {
    for (let i = 0; i < a.instances.size(); i++) {
        let instance = a.instances.getOr(i, Instance(0, makeTypeArgs()));
        let unit = fileOf(a.tree, instance.fn);
        let visible = a.imports.getOr(unit, makeAssigned());
        let local = analysis(a.tree);
        for (let j = 0; j < a.constants.size(); j++) {
            let id = a.constants.getOr(j, 0);
            local.types.put(id, a.types.getOr(id, ""));
        }
        let isolated = Analysis(local.stages, a.names, a.rules, a.instances, a.imports, a.policies, a.tree, local.types, local.bindings,
                                a.functions, a.records, a.constants, a.issues);
        checkFunction(isolated, instance.fn, visible, a.policies.contains(instance.fn), instance.actual);
        let plan = isolated.stages.ir;
        if (a.issues.size() == 0 && plan.functions.size() != 0) {
            // Publish only a direct return of a completed definition from
            // a type-only factory. Each instance owns its own handle arena.
            let t = a.tree;
            let params = parameters(t, instance.fn);
            for (let j = 0; j < params.size(); j++) {
                if (annotation(t, params.getOr(j, 0), "type") != "Type") {
                    report(a, instance.fn, "Builder factory requires type arguments only");
                    return;
                }
            }
            let body = childOf(t, instance.fn, "body");
            let block = astNode(t, body);
            let last = astAt(t, body, block.count - 1);
            let returned = childOf(t, last.child, "value");
            let result = plan.nodes.getOr(returned, emptyHandle());
            if (kindOf(t, last.child) != "ReturnStmt" || result.op != "function") {
                report(a, instance.fn, "Expected a direct generated function return");
                return;
            }
            let calls = a.stages.ir.factoryCalls;
            let site = 0;
            for (let j = 0; j < calls.size(); j++) {
                let call = calls.keyOr(j, 0);
                if (calls.getOr(call, -1) != i) { continue; }
                if (site == 0) {
                    site = call;
                    a.stages.plans.put(site, plan);
                    a.stages.ir.functions.push(site);
                }
                a.stages.ir.nodes.put(call, IRHandle("function", result.ty, result.owner, site, makeSymbols()));
            }
        }
        if (a.issues.size() > 0) { return; }
    }
}
