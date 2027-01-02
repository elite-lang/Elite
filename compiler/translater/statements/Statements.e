import compiler.translater.declarations.Lifecycle;
import compiler.translater.declarations.Objects;
import compiler.translater.declarations.Layout;
import compiler.translater.declarations.Reflection;
import compiler.translater.declarations.RuleEval;
import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;
import compiler.translater.expressions.Expressions;
import compiler.translater.ownership.Check;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.typesystem.types.Types;
import std.strings;

// Locals are keyed by declaration ID. Branches share type constraints,
// but copy the set of variables definitely written on entry.
@private func nested(s: Scope, assigned: Assigned, inference: Bool, loops: LoopPaths) -> Scope {
    return Scope(s.analysis, s.unit, s.visible, s.locals, assigned, s.result, inference, s.checking, loops, s.arguments, s.hints);
}

@private func resolveType(s: Scope, typeId: Int) -> String {
    let a = s.analysis;
    let t = a.tree;
    let declared = "";
    if (t.resolved.contains(typeId)) { return typeSyntax(t, typeId); }
    if (kindOf(t, typeId) == "ArrayType" || kindOf(t, typeId) == "RectArrayType") {
        let current = typeId;
        while (kindOf(t, current) == "ArrayType" || kindOf(t, current) == "RectArrayType") {
            let node = astNode(t, current);
            for (let i = 0; i < node.count; i++) {
                let item = astAt(t, current, i);
                if (item.field != "element") { inferExpr(s, item.child); }
            }
            current = childOf(t, current, "element");
        }
        let extent = childOf(t, typeId, "size");
        if (kindOf(t, extent) == "CallExpr" && callName(t, childOf(t, extent, "callee")) == "eval" &&
            a.bindings.getOr(childOf(t, extent, "callee"), 0) == 0) {
            let value = evaluateConstant(s, extent);
            if (value.kind == "Int" && value.number >= 0) {
                let element = typeSyntax(t, childOf(t, typeId, "element"));
                return "[" + element + ";" + toString(value.number) + "]";
            }
        }
        declared = arraySyntax(t, typeId, a.bindings, a.types);
        if (declared == "<invalid array length>") {
            let extent = childOf(t, typeId, "size");
            let before = a.issues.size();
            let n = RuleValue("", "", 0);
            if (kindOf(t, typeId) == "ArrayType") { n = evaluateConstant(s, extent); }
            if (n.kind == "Int" && n.number >= 0) {
                let element = typeSyntax(t, childOf(t, typeId, "element"));
                declared = "[" + element + ";" + toString(n.number) + "]";
                t.resolved.put(typeId, declared);
            } else if (a.issues.size() == before) {
                reject(s, typeId, "Expected a non-negative fixed array length");
            }
        }
    } else { declared = typeSyntax(t, typeId); }
    return declared;
}

// Resolve array extents in the declaring unit, before checking callers.
@private func resolveSignature(s: Scope, fn: Int) -> Void {
    let t = s.analysis.tree;
    let params = parameters(t, fn);
    for (let i = 0; i <= params.size(); i++) {
        let id = childOf(t, fn, "result");
        if (i < params.size()) { id = childOf(t, params.getOr(i, 0), "type"); }
        if (kindOf(t, id) == "ArrayType" || kindOf(t, id) == "RectArrayType") {
            let ty = resolveType(s, id);
            noteType(s.analysis, id, ty);
            if (i == params.size()) { noteType(s.analysis, fn, ty); }
        }
    }
}

@private func local(s: Scope, id: Int, start: Int) -> Void {
    let a = s.analysis;
    let t = a.tree;
    let init = childOf(t, id, "initializer");
    if (childOf(t, id, "type") != 0) {
        resolveAnnotations(s, childOf(t, id, "type"));
    }
    let typeId = childOf(t, id, "type");
    if (kindOf(t, typeId) == "ConstType") { typeId = childOf(t, typeId, "base"); }
    let declared = substitute(s, resolveType(s, typeId));
    let actual = "";
    let hint = declared;
    if (s.inference && (declared == "" || mentions(declared, "_"))) {
        hint = s.hints.getOr(id, declared);
    }
    if (init != 0) { actual = inferExpected(s, init, hint, id); }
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
    if (init != 0) { checkCopied(s, init, ty); }
    // Local aliases must be available before checking the next statement.
    // In a generator the same syntax can yield a different type on each call.
    if (ty == "Type" && s.result != "" && !a.meta.deferred.contains(id) && init != 0) {
        let value = evaluateConstant(s, init);
        if (value.kind == "Type") { a.meta.folded.put(id, value); }
    }
    if (kindOf(t, id) == "ConstDecl" && init != 0 && s.checking) {
        let value = evaluateConstant(s, init);
        if (value.kind != "" && value.kind != "error") { a.meta.folded.put(id, value); }
    }
    declareLocal(s, start, id, ty, init != 0);
}

@private func moveLocal(s: Scope, id: Int, start: Int) -> Void {
    let a = s.analysis;
    let t = a.tree;
    if (!ownsUnit(a, s.unit) && s.checking) { reject(s, id, "Move requires import ownership"); }
    let typeId = childOf(t, id, "type");
    let declared = substitute(s, resolveType(s, typeId));
    let value = childOf(t, id, "value");
    let actual = inferExpected(s, value, declared);
    let ty = declared;
    if (declared == "") { ty = actual; }
    else if (!knownType(s, ty)) { reject(s, typeId, "Unknown type: " + ty); }
    if (ty == "" || ty == "Void") { reject(s, id, "Cannot infer type: " + declName(t, id)); }
    requireType(s, value, actual, ty, "Initializer mismatch");
    declareLocal(s, start, id, ty, true);
}

@private func condition(s: Scope, id: Int) -> Void {
    let ty = inferExpr(s, id);
    if (ty != "Bool" && ty != "$IRScalar") { reject(s, id, "Expected Bool"); }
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
    let op = textOf(t, test, "op");
    if (s.arguments.size() > 0 && (op == "==" || op == "!=")) {
        let left = childOf(t, test, "left");
        let right = childOf(t, test, "right");
        let x = typeOperand(s, left);
        let y = typeOperand(s, right);
        if (x != "" && y != "") {
            let concrete = !s.arguments.contains(x) && !s.arguments.contains(y);
            if (concrete) {
                condition(s, test);
                let taken = childOf(t, id, "thenBranch");
                if ((x == y) != (op == "==")) { taken = childOf(t, id, "elseBranch"); }
                return taken != 0 && statement(s, taken, s.locals.size());
            }
            return refineBranches(s, id, test, op, left, right);
        }
    }
    condition(s, test);
    return alternatives(s, test, childOf(t, id, "thenBranch"), childOf(t, id, "elseBranch"));
}

@private func refined(s: Scope, key: String, ty: String) -> Scope {
    let args = s.arguments.clone();
    args.put(key, ty);
    return Scope(s.analysis, s.unit, s.visible, s.locals, s.assigned.clone(), applyTypes(args, s.result),
                 s.inference, s.checking, s.loops, args, s.hints);
}

@private func refineBranches(s: Scope, id: Int, test: Int, op: String, left: Int, right: Int) -> Bool {
    condition(s, test);
    let key = "";
    let ty = "";
    if (s.arguments.contains(textOf(s.analysis.tree, left, "name"))) {
        key = textOf(s.analysis.tree, left, "name");
        ty = typeOperand(s, right);
    } else if (s.arguments.contains(textOf(s.analysis.tree, right, "name"))) {
        key = textOf(s.analysis.tree, right, "name");
        ty = typeOperand(s, left);
    }
    let thenScope = s;
    let elseScope = s;
    if (key != "" && ty != "" && !s.arguments.contains(ty)) {
        if (op == "==") { thenScope = refined(s, key, ty); }
        else { elseScope = refined(s, key, ty); }
    }
    let yes = thenScope.assigned.clone();
    let no = elseScope.assigned.clone();
    let leftScope = nested(thenScope, yes, s.inference, s.loops);
    let rightScope = nested(elseScope, no, s.inference, s.loops);
    let thenStops = statement(leftScope, childOf(s.analysis.tree, id, "thenBranch"), s.locals.size());
    let other = childOf(s.analysis.tree, id, "elseBranch");
    let elseStops = false;
    if (other != 0) { elseStops = statement(rightScope, other, s.locals.size()); }
    for (let i = 0; i < s.locals.size(); i++) {
        joinAssigned(s, s.locals.getOr(i, 0), yes, no, thenStops, elseStops);
    }
    return thenStops && elseStops;
}

@private func checkMatch(s: Scope, id: Int) -> Bool {
    let t = s.analysis.tree;
    let test = childOf(t, id, "subject");
    let subject = inferExpr(s, test);
    if (subject != "Bool") {
        if (!matchPatterns(s, id, subject)) { return false; }
        let missing = makeAssigned();
        let stops = true;
        let arms = astNode(t, id);
        for (let i = 0; i < arms.count; i++) {
            let arm = astAt(t, id, i);
            if (arm.field != "arms") { continue; }
            let branchScope = nested(s, s.assigned.clone(), s.inference, s.loops);
            if (statement(branchScope, childOf(t, arm.child, "body"), s.locals.size())) { continue; }
            stops = false;
            for (let j = 0; j < s.locals.size(); j++) {
                let decl = s.locals.getOr(j, 0);
                if (!branchScope.assigned.contains(decl)) { missing.add(decl); }
            }
        }
        for (let i = 0; i < s.locals.size(); i++) {
            let decl = s.locals.getOr(i, 0);
            if (!missing.contains(decl)) { s.assigned.add(decl); }
        }
        return stops;
    }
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
            if (s.checking) { noteType(s.analysis, pattern, "Bool"); }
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
    let thenStops = statement(left, first, s.locals.size());
    let elseStops = false;
    if (other != 0) { elseStops = statement(right, other, s.locals.size()); }
    if (kindOf(t, test) == "BoolLiteral") {
        let value = astGet(t, test, "value");
        if (value.number == Int64(0)) { thenStops = true; } else { elseStops = true; }
    }
    for (let i = 0; i < s.locals.size(); i++) {
        let decl = s.locals.getOr(i, 0);
        joinAssigned(s, decl, yes, no, thenStops, elseStops);
    }
    return thenStops && elseStops;
}

// Intersect definite assignments at the latch and again at the exit.
@private func mergePaths(target: Assigned, paths: JumpStates) -> Void {
    if (paths.size() == 0) { return; }
    let first = paths.getOr(0, makeAssigned());
    target.clear();
    for (let i = 0; i < first.size(); i++) {
        let key = first.getOr(i, 0);
        let common = true;
        for (let j = 1; j < paths.size(); j++) {
            if (!paths.getOr(j, first).contains(key)) { common = false; break; }
        }
        if (common) { target.add(key); }
    }
}

@private func fieldFlag(t: AstTree, span: AstSpan, flag: String) -> Int {
    let data = makeAstValues();
    data.push(astText("name", flag));
    return astMake(t, "Identifier", span, data).id;
}

@private func boolNode(t: AstTree, span: AstSpan, value: Int) -> Int {
    let data = makeAstValues();
    data.push(astInteger("value", Int64(value)));
    return astMake(t, "BoolLiteral", span, data).id;
}

// Instantiate each field in its own scope before overload resolution. Keep
// declaration spans and give each iteration independent bindings and places.
@private func fieldBody(s: Scope, id: Int, name: String, field: Int, jumps: Symbols, flag: String) -> Int {
    let t = s.analysis.tree;
    let node = astNode(t, id);
    let data = makeAstValues();
    if (flag != "" && node.kind == "ContinueStmt") { jumps.push(1); }
    if (flag != "" && node.kind == "BreakStmt") {
        // End the one-shot iteration and suppress every later field.
        jumps.push(2);
        let store = makeAstValues();
        store.push(astText("op", "="));
        store.push(astChild("target", fieldFlag(t, node.span, flag)));
        store.push(astChild("value", boolNode(t, node.span, 0)));
        let stmt = makeAstValues();
        stmt.push(astChild("expression", astMake(t, "AssignExpr", node.span, store).id));
        data.push(astChild("statements", astMake(t, "ExprStmt", node.span, stmt).id));
        data.push(astChild("statements", astMake(t, "BreakStmt", node.span, makeAstValues()).id));
        return astMake(t, "Block", node.span, data).id;
    }
    if ((node.kind == "VarDecl" || node.kind == "ConstDecl" || node.kind == "Parameter" || node.kind == "ForEachStmt") && declName(t, id) == name) {
        reject(s, id, "Cannot shadow the field binding"); return id;
    }
    if (node.kind == "IfStmt") {
        let test = childOf(t, id, "condition");
        if (callName(t, childOf(t, test, "callee")) == "sameType" &&
            callName(t, childOf(t, test, "arguments")) == name + ".type") {
            let other = 0;
            let count = 0;
            let call = astNode(t, test);
            for (let i = 0; i < call.count; i++) {
                let item = astAt(t, test, i);
                if (item.field == "arguments") { other = item.child; count++; }
            }
            let ty = substitute(s, callName(t, other));
            if (count != 2 || !knownType(s, ty)) { reject(s, test, "Expected a known field type"); return id; }
            let block = childOf(t, id, "elseBranch");
            if (substitute(s, annotation(t, field, "type")) == ty) { block = childOf(t, id, "thenBranch"); }
            if (block == 0) { return astMake(t, "Block", node.span, data).id; }
            return fieldBody(s, block, name, field, jumps, flag);
        }
    }
    if (node.kind == "MemberExpr" && callName(t, id) == name + ".name") {
        data.push(astText("value", declName(t, field)));
        return astMake(t, "StringLiteral", node.span, data).id;
    }
    if (node.kind == "CallExpr" && callName(t, childOf(t, id, "callee")) == name + ".get") {
        let arg = childOf(t, id, "arguments");
        let count = 0;
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.field == "arguments") { count++; }
        }
        if (count != 1) { reject(s, id, "Expected one field receiver"); return id; }
        data.push(astChild("object", fieldBody(s, arg, name, field, jumps, flag)));
        data.push(astChild("member", childOf(t, field, "name")));
        return astMake(t, "MemberExpr", node.span, data).id;
    }
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.tag == "Child") {
            let inner = flag;
            if (node.kind == "ForStmt" || node.kind == "ForEachStmt" || node.kind == "WhileStmt" ||
                node.kind == "DoWhileStmt" || node.kind == "DoUntilStmt" || node.kind == "LambdaExpr") { inner = ""; }
            data.push(astChild(item.field, fieldBody(s, item.child, name, field, jumps, inner)));
        } else { data.push(item); }
    }
    return astMake(t, node.kind, node.span, data).id;
}

@private func expandFields(s: Scope, id: Int) -> Int {
    let t = s.analysis.tree;
    let range = childOf(t, id, "iterable");
    let ty = substitute(s, callName(t, childOf(t, range, "arguments")));
    let record = recordFor(s, ty);
    if (callName(t, childOf(t, range, "callee")) != "fields" || record == 0) {
        reject(s, id, "Expected fields of a known record"); return 0;
    }
    let layout = childOf(t, record, "body");
    let fields = astNode(t, layout);
    let loop = astNode(t, id);
    let flag = "$fields" + toString(id);
    let guarded = false;
    let body = makeAstValues();
    for (let i = 0; i < fields.count && s.analysis.issues.size() == 0; i++) {
        let item = astAt(t, layout, i);
        if (item.tag != "Child") { continue; }
        let jumps = makeSymbols();
        let block = fieldBody(s, childOf(t, id, "body"), declName(t, id), item.child, jumps, flag);
        if (jumps.size() > 0) {
            // A continue exits only this iteration, even under a runtime if.
            let literal = makeAstValues();
            literal.push(astInteger("value", Int64(0)));
            let once = makeAstValues();
            once.push(astChild("body", block));
            once.push(astChild("condition", astMake(t, "BoolLiteral", loop.span, literal).id));
            block = astMake(t, "DoWhileStmt", loop.span, once).id;
        }
        if (guarded) {
            let branch = makeAstValues();
            branch.push(astChild("condition", fieldFlag(t, loop.span, flag)));
            branch.push(astChild("thenBranch", block));
            block = astMake(t, "IfStmt", loop.span, branch).id;
        } else {
            for (let j = 0; j < jumps.size(); j++) {
                if (jumps.getOr(j, 0) != 2) { continue; }
                let decl = makeAstValues();
                decl.push(astChild("name", fieldFlag(t, loop.span, flag)));
                decl.push(astChild("initializer", boolNode(t, loop.span, 1)));
                body.push(astChild("statements", astMake(t, "VarDecl", loop.span, decl).id));
                guarded = true;
                break;
            }
        }
        body.push(astChild("statements", block));
    }
    return astMake(t, "Block", loop.span, body).id;
}

@private func statement(s: Scope, id: Int, start: Int) -> Bool {
    let t = s.analysis.tree;
    let kind = kindOf(t, id);
    if (kind == "VisibleDecl") { return statement(s, bareDecl(t, id), start); }
    if (kind == "Block") { return block(s, id, s.locals.size()); }
    if (kind == "VarDecl" && textOf(t, childOf(t, id, "initializer"), "op") == "thread") {
        let init = childOf(t, id, "initializer");
        let call = childOf(t, init, "left");
        let failure = childOf(t, childOf(t, init, "right"), "body");
        if (childOf(t, id, "type") != 0) { reject(s, id, "thread requires an inferred binding"); }
        if (kindOf(t, call) != "CallExpr" || inferExpr(s, call) != "Int") { reject(s, call, "Expected Int worker call"); }
        if (astNode(t, failure).count != 1 || kindOf(t, astAt(t, failure, 0).child) != "ReturnStmt") {
            reject(s, init, "thread else must return");
        } else { block(conditionalScope(s), failure, s.locals.size()); }
        declareLocal(s, start, id, "$ThreadJob", true);
        return false;
    }
    if (kind == "VarDecl" || kind == "ConstDecl") { local(s, id, start); return false; }
    if (kind == "StructDecl" && s.analysis.meta.deferred.contains(id)) {
        declareLocal(s, start, id, "Type", true);
        return false;
    }
    if (kind == "MoveDecl") { moveLocal(s, id, start); return false; }
    if (kind == "MoveStmt") {
        let target = childOf(t, id, "target");
        let value = childOf(t, id, "value");
        let expected = inferExpr(s, target);
        let actual = inferExpected(s, value, expected);
        requireType(s, value, actual, expected, "Move type mismatch");
        return false;
    }
    if (kind == "DeleteArrayStmt") {
        let target = inferExpr(s, childOf(t, id, "target"));
        if (!heapArray(target)) { reject(s, id, "delete[] requires a heap array"); }
        return false;
    }
    if (kind == "DeleteStmt") {
        let target = childOf(t, id, "target");
        let ty = inferExpr(s, target);
        let decl = s.analysis.bindings.getOr(target, 0);
        if (pointerBase(ty) == "") {
            reject(s, target, "Expected local allocation");
        } else if (kindOf(t, recordFor(s, pointerBase(ty))) == "UnionDecl" &&
            kindOf(t, childOf(t, decl, "initializer")) != "NewExpr") {
            reject(s, target, "Expected local allocation");
        }
        if (!ownsUnit(s.analysis, s.unit) && kindOf(t, target) == "Identifier") {
            s.assigned.erase(s.analysis.bindings.getOr(target, 0));
        }
        return false;
    }
    if (kind == "ExprStmt") {
        let expr = childOf(t, id, "expression");
        if (textOf(t, expr, "op") == "parallel") {
            let group = childOf(t, childOf(t, expr, "operand"), "body");
            let count = astNode(t, group).count;
            for (let i = 0; i < count; i++) {
                let binding = astAt(t, group, i).child;
                let call = childOf(t, binding, "initializer");
                if (kindOf(t, binding) != "VarDecl" || kindOf(t, call) != "CallExpr" || inferExpr(s, call) != "Int") {
                    reject(s, binding, "parallel requires Int workers"); return false;
                }
                let ty = annotation(t, binding, "type");
                if (ty != "" && ty != "Int") { reject(s, binding, "parallel requires Int workers"); }
            }
            for (let i = 0; i < count; i++) { declareLocal(s, start, astAt(t, group, i).child, "Int", true); }
        } else { inferExpr(s, expr); }
        return false;
    }
    if (kind == "DeferStmt") {
        let action = childOf(t, id, "action");
        if (kindOf(t, action) == "DeleteArrayStmt" || kindOf(t, action) == "DeleteStmt") { return statement(conditionalScope(s), action, start); }
        if (kindOf(t, action) != "ExprStmt") {
            reject(s, action, "defer requires an expression statement");
            return false;
        }
        // Registration checks names now but doesn't initialize any local.
        let expr = childOf(t, action, "expression");
        let ty = inferExpr(conditionalScope(s), expr);
        if (kindOf(t, expr) != "AssignExpr" && ty != "Void") {
            reject(s, expr, "defer requires a Void action");
        }
        return false;
    }
    if (kind == "ReturnStmt") {
        let value = childOf(t, id, "value");
        if (value == 0) {
            if (s.result != "Void") { reject(s, id, "Return type mismatch: expected " + s.result); }
        } else {
            let expected = substitute(s, s.result);
            let actual = inferExpected(s, value, expected);
            requireType(s, value, actual, expected, "Return type mismatch");
        }
        return true;
    }
    if (kind == "ForEachStmt") {
        let key = callName(t, childOf(t, childOf(t, id, "iterable"), "arguments"));
        if (s.arguments.getOr(key, "") == key && key != "") { return false; }
        let loops = s.analysis.meta.ir.fieldLoops;
        let expanded = loops.getOr(id, 0);
        if (expanded == 0) {
            expanded = expandFields(s, id);
            if (expanded == 0 || s.analysis.issues.size() > 0) { return false; }
            loops.put(id, expanded);
        }
        return statement(s, expanded, start);
    }
    if (kind == "MatchStmt") { return checkMatch(s, id); }
    if (kind == "IfStmt") {
        let control = s.analysis.meta.ir.control;
        control.push(id);
        let stops = branch(s, id);
        control.removeAt(control.size() - 1);
        return stops;
    }
    if (kind == "WhileStmt" || kind == "ForStmt" || kind == "DoWhileStmt" || kind == "DoUntilStmt") {
        let base = s.locals.size();
        let post = kind == "DoWhileStmt" || kind == "DoUntilStmt";
        let test = childOf(t, id, "condition");
        if (kind == "ForStmt") { statement(s, childOf(t, id, "init"), base); }
        if (!post) { condition(s, test); }
        let paths = loopPaths(true);
        let body = nested(s, s.assigned.clone(), s.inference, paths);
        let control = s.analysis.meta.ir.control;
        control.push(id);
        let stops = statement(body, childOf(t, id, "body"), s.locals.size());
        control.removeAt(control.size() - 1);
        if (!stops) { paths.repeats.push(body.assigned.clone()); }
        mergePaths(body.assigned, paths.repeats);
        if (kind == "ForStmt") { inferExpr(body, childOf(t, id, "step")); }
        if (post) { condition(body, test); }
        let forever = kindOf(t, test) == "BoolLiteral" &&
            ((astGet(t, test, "value").number != Int64(0)) != (kind == "DoUntilStmt"));
        if (!forever) {
            if (!post) { paths.exits.push(s.assigned.clone()); }
            else if (paths.repeats.size() > 0) { paths.exits.push(body.assigned.clone()); }
        }
        mergePaths(s.assigned, paths.exits);
        popLocals(s, base);
        return paths.exits.size() == 0;
    }
    if (kind == "BreakStmt" || kind == "ContinueStmt") {
        if (!s.loops.active) { reject(s, id, "Loop control outside loop"); }
        else if (kind == "BreakStmt") { s.loops.exits.push(s.assigned.clone()); }
        else { s.loops.repeats.push(s.assigned.clone()); }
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

// Keep declaration constraints in sync with Stage 0's validateOperator.
// Type parameters do not contribute to operator arity.
@private func checkOperator(s: Scope, fn: Int) -> Void {
    let a = s.analysis;
    let t = a.tree;
    let op = declName(t, fn);
    if (op == "") { return; }
    for (let i = 0; i < len(op); i++) {
        if (view("!%&*+-/<=>?@^|~").find(op[i:i + 1]) < 0) { return; }
    }
    let reserved = op == "=" || op == "+=" || op == "-=" || op == "*=" || op == "/=" ||
        op == "%=" || op == "&&" || op == "||" || op == "++" || op == "--" ||
        op == "&=" || op == "|=" || op == "^=" || op == "<<=" || op == ">>=";
    let comparison = op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=";
    let binary = op == "*" || op == "/" || op == "%" || op == "**" || op == "&" ||
        op == "|" || op == "^" || op == "<<" || op == ">>";
    let unary = op == "!" || op == "~";
    let n = 0;
    let userType = false;
    let params = parameters(t, fn);
    for (let i = 0; i < params.size(); i++) {
        let ty = substitute(s, signatureType(a, params.getOr(i, 0), "type"));
        if (ty == "Type") { continue; }
        n++;
        if (recordFor(s, ty) != 0 || genericRecord(s, familyName(ty)) > 0) { userType = true; }
    }
    if (reserved || n < 1 || n > 2 || (n == 1 && (binary || comparison)) || (n == 2 && unary)) {
        reject(s, fn, "Invalid operator or arity: " + op);
    } else if (comparison && s.result != "Bool") {
        reject(s, fn, "Comparison must return Bool: " + op);
    } else if (!userType && (comparison || binary || unary || op == "+" || op == "-")) {
        reject(s, fn, "Cannot overload built-in operator: " + op);
    }
}

// Runtime defaults are literals in the declaring scope. Metadata functions
// evaluate dependent defaults in the compile-time interpreter instead.
@private func literalDefault(s: Scope, id: Int, ty: String) -> Bool {
    let kind = kindOf(s.analysis.tree, id);
    return kind == "IntLiteral" || kind == "WideIntLiteral" || kind == "FloatLiteral" ||
        kind == "BoolLiteral" || kind == "StringLiteral" || kind == "NullLiteral" ||
        (kind == "MemberExpr" && kindOf(s.analysis.tree, recordFor(s, ty)) == "EnumDecl");
}

@private func visitFunction(s: Scope, fn: Int) -> Void {
    let a = s.analysis;
    let t = a.tree;
    let params = parameters(t, fn);
    let optional = false;
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        let ty = substitute(s, signatureType(a, param, "type"));
        if (ty == "Type" && !a.names.metadata.contains(fn)) {
            declareLocal(s, 0, param, "Type", true);
            continue;
        }
        if (startsWith(ty, "[]const ")) {
            let element = ty[8:len(ty)];
            if (childOf(t, fn, "body") == 0 || childOf(t, param, "defaultValue") != 0 ||
                s.arguments.size() != 0 || hasModifier(t, fn, "c")) {
                reject(s, param, "Expected a borrowed Slice(T) parameter on an Elite function");
            }
            if (element == "Void" || !knownType(s, element) || managedType(a, s.unit, element)) {
                reject(s, param, "Invalid slice element");
            }
        } else if (ty == "Void" || !knownType(s, ty)) {
            reject(s, childOf(t, param, "type"), "Unknown type: " + ty);
        }
        let init = childOf(t, param, "defaultValue");
        if (init != 0) {
            optional = true;
            if (!a.names.metadata.contains(fn) && !hasModifier(t, fn, "comptime") && !literalDefault(s, init, ty)) {
                reject(s, init, "Expected literal default: " + declName(t, param));
            }
            let actual = inferExpected(s, init, ty);
            requireType(s, init, actual, ty, "Default value mismatch");
        } else if (optional) { reject(s, param, "Required parameter after default"); }
        declareLocal(s, 0, param, ty, true);
    }
    if (s.checking) { checkOperator(s, fn); }
    if (!knownType(s, s.result)) { reject(s, fn, "Unknown type: " + s.result); }
    let body = childOf(t, fn, "body");
    if (body != 0 && !block(s, body, 0) && s.result != "Void") {
        reject(s, fn, "missing return in " + declName(t, fn));
    }
}

// Widen holes until all assignment constraints stabilize. Only the final
// walk emits use-before-write and conversion errors, in source order.
func checkFunction(a: Analysis, fn: Int, visible: Assigned, inference: Bool, actual: TypeArgs) -> Void {
    let t = a.tree;
    let params = parameters(t, fn);
    if (hasModifier(t, fn, "runtime") && hasModifier(t, fn, "comptime")) {
        report(a, fn, "Conflicting stages @runtime and @comptime");
        return;
    }
    if (dependentPrefix(a, fn, params) > 0) { return; }
    // Reflected predicates are validated at the constraint use site.
    if (hasModifier(t, fn, "comptime") && params.size() > 0 &&
        annotation(t, params.getOr(0, 0), "type") == "Type" && annotation(t, fn, "result") == "Bool") { return; }
    if (hasModifier(t, fn, "comptime") && annotation(t, fn, "result") == "Constraint") { return; }
    let generic = false;
    let result = signatureType(a, fn, "result");
    let bound = actual;
    if (bound.size() == 0 && !a.names.metadata.contains(fn)) {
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
            if (!used && mentionsName(t, childOf(t, fn, "body"), key)) { used = true; }
            if (!used) { report(a, fn, "Cannot infer unused type parameter: " + key); return; }
        }
        if (generic) {
            if (inference) { a.policies.add(fn); }
            if (!runtimeGeneric(a, fn)) { return; }
            bound = identityArgs(a, fn);
        }
    }
    result = applyTypes(bound, result);
    let unit = fileOf(t, fn);
    // Evidence belongs to one specialization, even when AST IDs are shared.
    let hints = makeNodeTypes();
    let checking = false;
    for (let pass = 0; pass <= t.nodes.size() + 1; pass++) {
        let before = typeRevision(a);
        let oldHints = hints.clone();
        let s = Scope(a, unit, visible, makeSymbols(), makeAssigned(), result, inference, checking, loopPaths(false), bound, hints);
        let owner = a.bindings.getOr(fn, 0);
        if (objectKind(kindOf(t, owner))) { s.locals.push(owner); }
        visitFunction(s, fn);
        if (checking && a.issues.size() == 0 && !a.names.metadata.contains(fn)) {
            foldBody(s, childOf(t, fn, "body"));
        }
        if (checking || a.issues.size() > 0) { return; }
        checking = before == typeRevision(a) && oldHints.size() == hints.size();
        for (let i = 0; checking && i < hints.size(); i++) {
            let key = hints.keyOr(i, 0);
            if (oldHints.getOr(key, "") != hints.getOr(key, "")) { checking = false; }
        }
    }
    report(a, fn, "Type inference did not converge");
}

@private func familyFor(s: Scope, id: Int, qualifiers: Qualifiers) -> Int {
    let a = s.analysis;
    let t = a.tree;
    let path = textOf(t, childOf(t, id, "family"), "name");
    let split = len(path) - 1;
    while (split >= 0 && path[split] != UInt8(46)) { split--; }
    let name = path[split + 1:len(path)];
    let visible = s.visible;
    if (split >= 0) { visible = qualifiers.getOr(path[0:split], makeAssigned()); }
    let found = resolveFamily(s, name, visible, split < 0);
    if (found < 0) { report(a, id, "Ambiguous record template: " + name); return 0; }
    if (found == 0) { report(a, id, "Unknown record template: " + path); }
    return found;
}

func prepareRecords(a: Analysis, root: Int, visible: Assigned, qualifiers: Qualifiers) -> Void {
    let t = a.tree;
    let s = Scope(a, fileOf(t, root), visible, makeSymbols(), makeAssigned(), "", false, true, loopPaths(false), makeTypeArgs(), makeNodeTypes());
    for (let i = 0; i < a.records.size(); i++) {
        let id = a.records.getOr(i, 0);
        if (fileOf(t, id) != s.unit) { continue; }
        if (kindOf(t, id) == "GenericStructDecl") {
            let params = parameters(t, id);
            let seen = makeTypeArgs();
            for (let j = 0; j < params.size(); j++) {
                let name = textOf(t, params.getOr(j, 0), "name");
                if (seen.contains(name)) { report(a, id, "Duplicate type parameter: " + name); return; }
                seen.put(name, name);
            }
            let body = childOf(t, id, "body");
            let fields = astNode(t, body);
            for (let j = 0; j < fields.count; j++) {
                let item = astAt(t, body, j);
                if (kindOf(t, item.child) != "VarDecl" || childOf(t, item.child, "type") == 0) {
                    report(a, id, "Expected explicitly typed field in " + declName(t, id));
                    return;
                }
            }
        }
        if (kindOf(t, id) != "RecordSpecialization") { continue; }
        let family = familyFor(s, id, qualifiers);
        if (family == 0) { return; }
        let params = parameters(t, family);
        let args = makeTypeArgs();
        let spec = astNode(t, id);
        let n = 0;
        for (let j = 0; j < spec.count; j++) {
            let item = astAt(t, id, j);
            if (item.field != "arguments") { continue; }
            let ty = typeSyntax(t, item.child);
            if (!knownType(s, ty)) { report(a, item.child, "Unknown type: " + ty); return; }
            if (n < params.size()) { args.put(textOf(t, params.getOr(n, 0), "name"), ty); }
            n++;
        }
        if (n != params.size()) { report(a, id, "Wrong type argument count: " + declName(t, family)); return; }
        a.layouts.put(id, RecordLayout(childOf(t, family, "body"), args));
    }
}

// Only by-value edges contribute to a layout cycle. Pointers break the chain.
// Track applied types separately so Box(Box(Int)) can visit Box(Int).
@private func recursiveLayout(s: Scope, id: Int, ty: String, active: TypeArgs, done: TypeArgs) -> Bool {
    if (id == 0 || done.contains(ty)) { return false; }
    let t = s.analysis.tree;
    if (active.contains(ty)) { return true; }
    // Growing applications such as A(T) --> A(A(T)) never repeat a
    // concrete type. Respect nativeLayout's recursion limit in that case.
    if (active.size() > 64 || len(ty) > 65536) {
        reject(s, id, "Record layout too complex");
        return false;
    }
    active.put(ty, ty);
    let layout = layoutForType(s, id, ty);
    let node = astNode(t, layout.body);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, layout.body, i);
        let member = recordField(t, layout, item.child);
        while (arrayElement(member) != "") { member = arrayElement(member); }
        let next = recordFor(s, member);
        if (familyName(member) != "") { next = genericRecord(s, familyName(member)); }
        if (next > 0 && fileOf(t, next) == s.unit && recursiveLayout(s, next, member, active, done)) { return true; }
    }
    active.erase(ty);
    done.put(ty, ty);
    return false;
}

@private func checkRecord(s: Scope, id: Int) -> Void {
    let t = s.analysis.tree;
    let layout = recordLayout(s.analysis, id);
    let body = layout.body;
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
        if (kindOf(t, field) != "VarDecl" || (kindOf(t, id) == "UnionDecl" && childOf(t, field, "initializer") != 0)) {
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
        let ty = recordField(t, layout, field);
        if (ty == "Void") { reject(s, id, "Void field: " + name); return; }
        if (!knownPattern(s, ty, placeholders)) {
            reject(s, field, "Unknown type: " + ty);
            return;
        }
        let init = childOf(t, field, "initializer");
        if (init != 0 && knownType(s, ty)) {
            if (!literalDefault(s, init, ty)) { reject(s, init, "Expected literal default: " + name); }
            requireType(s, init, inferExpected(s, init, ty), ty, "Field initializer mismatch");
        }
        if (kindOf(t, id) == "UnionDecl") { checkStorage(s, field, ty, makeAssigned()); }
        if (!s.analysis.layouts.contains(id)) { noteType(s.analysis, field, ty); }
    }
}

// Propagate evaluation requirements backwards through local, unambiguous
// calls. Each body is scanned once, including branches and initializers.
@private func deferDependentCalls(s: Scope, root: Int) -> Void {
    let a = s.analysis;
    let t = a.tree;
    let callers = makeFunctionIndex();
    let queue = makeSymbols();
    let unit = astNode(t, root);
    for (let i = 0; i < unit.count; i++) {
        let fn = bareDecl(t, astAt(t, root, i).child);
        if (kindOf(t, fn) != "FunctionDecl" || !hasModifier(t, fn, "comptime")) { continue; }
        if (a.names.metadata.contains(fn)) {
            let params = parameters(t, fn);
            if (params.size() > 1 && annotation(t, params.getOr(0, 0), "type") == "Type") { queue.push(fn); }
            continue;
        }
        let body = childOf(t, fn, "body");
        if (body == 0 || matchingFunctions(s, declName(t, fn)).size() != 1) { continue; }
        let pending = makeSymbols();
        pending.push(body);
        while (pending.size() > 0) {
            let last = pending.size()-1;
            let id = pending.getOr(last, 0);
            pending.removeAt(last);
            let node = astNode(t, id);
            if (node.kind == "FunctionDecl" || node.kind == "LambdaExpr" || node.kind == "QuoteExpr") { continue; }
            if (node.kind == "CallExpr") {
                let target = childOf(t, id, "callee");
                if (kindOf(t, target) == "Identifier") {
                    let name = callName(t, target);
                    let choices = matchingFunctions(s, name);
                    if (choices.size() > 0 && fileOf(t, choices.getOr(0, 0)) == fileOf(t, fn)) {
                        let list = callers.getOr(name, makeSymbols());
                        if (!callers.contains(name)) { callers.put(name, list); }
                        list.push(fn);
                    }
                }
            }
            for (let j = 0; j < node.count; j++) {
                let item = astAt(t, id, j);
                if (item.tag == "Child") { pending.push(item.child); }
            }
        }
    }
    for (let i = 0; i < queue.size(); i++) {
        let list = callers.getOr(declName(t, queue.getOr(i, 0)), makeSymbols());
        for (let j = 0; j < list.size(); j++) {
            let fn = list.getOr(j, 0);
            if (a.names.metadata.contains(fn)) { continue; }
            a.names.metadata.add(fn);
            astWalk(t, childOf(t, fn, "body"), (id: Int) => a.meta.deferred.add(id));
            queue.push(fn);
        }
    }
}

func checkUnit(a: Analysis, root: Int, visible: Assigned, inherited: Bool = false) -> Void {
    let t = a.tree;
    a.imports.put(fileOf(t, root), visible);
    let node = astNode(t, root);
    let inference = inherited;
    let globals = makeSymbols();
    let ready = makeAssigned();
    let moduleScope = Scope(a, fileOf(t, root), visible, globals, ready, "", inference, true, loopPaths(false), makeTypeArgs(), makeNodeTypes());
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, root, i);
        if (kindOf(t, bareDecl(t, item.child)) == "FunctionDecl") {
            let fn = bareDecl(t, item.child);
            classifyMetadata(moduleScope, fn);
            if (a.names.metadata.contains(fn)) {
                astWalk(t, childOf(t, fn, "body"), (id: Int) => a.meta.deferred.add(id));
            }
        }
    }
    deferDependentCalls(moduleScope, root);
    let done = makeTypeArgs();
    linkObjects(moduleScope);
    if (a.issues.size() != 0) { return; }
    // Check file-level data before any function uses it.
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, root, i);
        let id = bareDecl(t, item.child);
        let kind = kindOf(t, id);
        let s = Scope(a, fileOf(t, root), visible, globals, ready, "", inference, true, loopPaths(false), makeTypeArgs(), makeNodeTypes());
        if (objectKind(kind)) { validateObject(s, id); }
        if (kind == "ImportDecl" && textOf(t, id, "path") == "inference") { inference = true; }
        if (kind == "VarDecl" || kind == "ConstDecl") {
            local(s, id, 0);
            let init = childOf(t, id, "initializer");
            if (init != 0 && a.issues.size() == 0 && (kind == "VarDecl" || metadataType(s, a.types.getOr(id, ""), makeAssigned()))) {
                let value = evaluateConstant(s, init);
                if (value.kind != a.types.getOr(id, "")) { reject(s, id, "Compile-time initializer mismatch"); }
                a.meta.folded.put(id, value);
            }
        }
        // Diagnose script expressions in source order before the later
        // unsupported-declaration check. They are not constant initializers.
        if (kind == "ReturnStmt" || kind == "ExprStmt") {
            let script = Scope(a, s.unit, visible, globals, ready, "Int", inference, true, loopPaths(false), s.arguments, s.hints);
            statement(script, id, 0);
        }
        if (kind == "LifecycleDecl") { declareLifecycle(a, id); }
        if (kind == "EnumDecl") { checkEnum(s, id); }
        if (kind == "UnionDecl") {
            checkRecord(s, id);
            if (a.issues.size() == 0) { a.names.sizes.put(id, nativeLayout(s, declName(t, id)).bytes); }
        }
        if (kind == "GenericStructDecl") { checkRecord(s, id); }
        if (kind == "StructDecl" || kind == "RecordSpecialization") {
            resolveAnnotations(s, id);
            checkRecord(s, id);
            // Records containing descriptors are evaluated in RuleEval and
            // have no runtime storage, even if the final result is scalar.
            if (kind == "StructDecl" && metadataType(s, declName(t, id), makeAssigned())) {
                a.names.metadata.add(id);
            }
            if (recursiveLayout(s, id, declName(t, id), makeTypeArgs(), done)) { report(a, id, "Recursive value field in " + declName(t, id)); }
        }
        if (a.issues.size() > 0) { return; }
    }
    let signatureScope = Scope(a, fileOf(t, root), visible, globals, ready, "", inference, true, loopPaths(false), makeTypeArgs(), makeNodeTypes());
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, root, i);
        if (kindOf(t, bareDecl(t, item.child)) == "FunctionDecl") {
            let fn = bareDecl(t, item.child);
            resolveAnnotations(moduleScope, childOf(t, fn, "result"));
            let params = parameters(t, fn);
            if (dependentPrefix(a, fn, params) > 0) { continue; }
            for (let j = 0; j < params.size(); j++) {
                resolveAnnotations(moduleScope, childOf(t, params.getOr(j, 0), "type"));
            }
            noteType(a, fn, annotation(t, fn, "result"));
            resolveSignature(signatureScope, fn);
            bindLifecycle(a, fn);
        }
        if (a.issues.size() > 0) { return; }
    }
    inference = inherited;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, root, i);
        let id = bareDecl(t, item.child);
        let kind = kindOf(t, id);
        if (kind == "ImportDecl") {
            if (textOf(t, id, "path") == "inference") { inference = true; }
        } else if (kind == "FunctionDecl") { checkFunction(a, id, visible, inference, makeTypeArgs()); }
        else if (objectKind(kind)) {
            let body = childOf(t, id, "body");
            let members = astNode(t, body);
            for (let j = 0; j < members.count; j++) {
                let member = bareDecl(t, astAt(t, body, j).child);
                if (kindOf(t, member) == "FunctionDecl") {
                    checkFunction(a, member, visible, inference, makeTypeArgs());
                } else {
                    let init = childOf(t, member, "initializer");
                    if (init != 0) {
                        let ty = annotation(t, member, "type");
                        requireType(moduleScope, init, inferExpected(moduleScope, init, ty), ty, "Field type mismatch");
                    }
                }
            }
        }
        else if (kind == "NamespaceDecl") { checkUnit(a, childOf(t, id, "body"), visible, inference); }
        else if (kind != "EnumDecl" && kind != "UnionDecl" && kind != "StructDecl" && kind != "GenericStructDecl" && kind != "RecordSpecialization" && kind != "ConstDecl" && kind != "VarDecl" && kind != "MacroDecl" && kind != "LifecycleDecl" && kind != "TemplateDecl" && kind != "AnnotationDecl") { report(a, id, "Unsupported top-level declaration: " + kind); }
        if (a.issues.size() > 0) { return; }
    }
}

// Check each demanded specialization once in the declaring module's scope.
// Nested generic calls may append work, including recursive references.
func checkInstances(a: Analysis) -> Void {
    for (let i = 0; i < a.instances.size(); i++) {
        let instance = a.instances.getOr(i, specialization(0, makeTypeArgs()));
        let unit = fileOf(a.tree, instance.fn);
        let visible = a.imports.getOr(unit, makeAssigned());
        let local = analysis(a.tree);
        for (let j = 0; j < a.constants.size(); j++) {
            let id = a.constants.getOr(j, 0);
            instance.types.put(id, a.types.getOr(id, ""));
        }
        for (let j = 0; j < a.bindings.size(); j++) {
            let id = a.bindings.keyOr(j, 0);
            let target = a.bindings.getOr(id, 0);
            if (objectKind(kindOf(a.tree, target))) { instance.bindings.put(id, target); }
        }
        let shared = a.meta;
        let meta = MetaStore(local.meta.ir, shared.parents, shared.roots, shared.edits, shared.operations, shared.unsigneds,
            shared.floats, shared.arguments, shared.deferred, shared.folded, shared.objects, shared.typeOnly, shared.lists, shared.owners, shared.shapes);
        let isolated = Analysis(local.cells, local.captures, meta, a.names, a.rules, a.instances, instance.calls, a.imports, a.policies, a.tree, instance.types, instance.bindings,
                                a.functions, a.records, a.layouts, a.constants, a.issues, a.clones, a.owners, a.providers, a.lives, makeRevisions(), a.templates);
        checkFunction(isolated, instance.fn, visible, a.policies.contains(instance.fn), instance.actual);
        if (a.issues.size() > 0) { return; }
    }
}

// Keep the raw 64 bits for unsigned tags as well as signed discriminants.
@private func checkEnum(s: Scope, id: Int) -> Void {
    let a = s.analysis;
    let t = a.tree;
    let base = annotation(t, id, "underlying");
    if (base == "") { base = "Int"; }
    let bits = numericWidth(base);
    if (bits == 0 || floating(base)) { reject(s, id, "Enum underlying type must be an integer"); return; }
    let unsigned = unsignedInteger(base);
    if (!unsigned) { bits--; }
    let maximum = Int64(0);
    for (let i = 0; i < bits && i < 63; i++) { maximum = maximum * Int64(2) + Int64(1); }
    if (bits == 64) { maximum = Int64(-1); }
    let minimum = Int64(0);
    if (!unsigned) { minimum = -maximum - Int64(1); }
    let node = astNode(t, id);
    let previous = Int64(0);
    let first = true;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field != "variants") { continue; }
        let variant = item.child;
        let name = declName(t, variant);
        let init = childOf(t, variant, "initializer");
        let value = Int64(0);
        let overflow = "Enum value out of range: " + name;
        if (init == 0) {
            if (!first && previous == maximum) { reject(s, variant, overflow); return; }
            if (!first) { value = Int64(UInt64(previous) + UInt64(1)); }
        } else {
            let negative = kindOf(t, init) == "UnaryExpr" && textOf(t, init, "op") == "-";
            if (negative) { init = childOf(t, init, "operand"); }
            if (kindOf(t, init) == "WideIntLiteral") {
                let digits = view(textOf(t, init, "spelling"));
                let wide = UInt64(0);
                for (let j = 0; j < digits.size(); j++) {
                    wide = wide * UInt64(10) + UInt64(digits.byteAt(j) - 48);
                }
                value = Int64(wide);
                if ((base != "UInt64" || negative) && !(base == "Int64" && negative && value == minimum)) {
                    reject(s, variant, overflow); return;
                }
            } else if (kindOf(t, init) == "IntLiteral") {
                value = astGet(t, init, "value").number;
                if (negative) { value = -value; }
                if (value < minimum || (bits != 64 && value > maximum)) { reject(s, variant, overflow); return; }
            } else { reject(s, variant, "Expected integer literal for enum variant: " + name); return; }
        }
        for (let j = 0; j < i; j++) {
            let prior = astAt(t, id, j);
            if (prior.field != "variants") { continue; }
            if (declName(t, prior.child) == name) { reject(s, variant, "Duplicate enum variant: " + name); return; }
            if (a.names.numbers.getOr(prior.child, Int64(0)) == value) { reject(s, variant, "Duplicate enum value: " + name); return; }
        }
        a.names.numbers.put(variant, value);
        previous = value;
        first = false;
    }
}

@private func checkStorage(s: Scope, field: Int, ty: String, path: Assigned) -> Void {
    let element = arrayElement(ty);
    if (element != "") { checkStorage(s, field, element, path); return; }
    if (familyName(ty) == "Fn") { reject(s, field, "Union fields must be trivial"); return; }
    let record = recordFor(s, ty);
    if (record == 0) { return; }
    if (path.contains(record)) { reject(s, field, "Recursive value type: " + ty); return; }
    path.add(record);
    let t = s.analysis.tree;
    let layout = recordLayout(s.analysis, record);
    let body = layout.body;
    let node = astNode(t, body);
    for (let i = 0; i < node.count; i++) {
        checkStorage(s, field, recordField(t, layout, astAt(t, body, i).child), path);
    }
    path.erase(record);
}
