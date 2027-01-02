import compiler.ast.Tree;
import compiler.sema.Model;

// Scalar subset of the bootstrap projection. Keep evaluated values separate
// from node bindings, including a successfully folded zero.
@private func stagedScalar(a: Analysis, id: Int, env: NodeRefs, fuel: Symbols, depth: Int) -> Int {
    if (a.issues.size() > 0) { return 0; }
    if (depth >= 64 || fuel.size() >= 4096) {
        report(a, id, "Compile-time evaluation limit exceeded");
        return 0;
    }
    fuel.push(id);
    let t = a.tree;
    let kind = kindOf(t, id);
    let ty = a.types.getOr(id, "");
    if (ty != "Int" && ty != "Bool") {
        report(a, id, "Expected a scalar compile-time value");
        return 0;
    }
    if (kind == "IntLiteral" || kind == "BoolLiteral") {
        let literal = astGet(t, id, "value");
        return Int(literal.number);
    }
    if (kind == "Identifier") {
        let key = a.bindings.getOr(id, 0);
        if (env.contains(key)) { return env.getOr(key, 0); }
        report(a, id, "Compile-time evaluation: cannot access runtime storage");
        return 0;
    }
    if (a.stages.inputs.contains(id)) {
        return stagedScalar(a, a.stages.inputs.getOr(id, 0), env, fuel, depth + 1);
    }
    if (kind == "BinaryExpr") {
        let op = textOf(t, id, "op");
        let left = stagedScalar(a, childOf(t, id, "left"), env, fuel, depth + 1);
        let right = stagedScalar(a, childOf(t, id, "right"), env, fuel, depth + 1);
        if (op == "+") { return left + right; }
        if (op == "-") { return left - right; }
        if (op == "*") { return left * right; }
        if (op == "==") { if (left == right) { return 1; } return 0; }
    }
    if (kind == "CallExpr") {
        let fn = a.bindings.getOr(childOf(t, id, "callee"), 0);
        if (fn != 0 && hasModifier(t, fn, "runtime")) {
            report(a, id, "Cannot execute @runtime function at compile time: " + declName(t, fn));
            return 0;
        }
        let body = childOf(t, fn, "body");
        let block = astNode(t, body);
        if (body != 0 && block.count == 1) {
            let stmt = childOf(t, body, "statements");
            let params = parameters(t, fn);
            let nested = makeNodeRefs();
            let n = 0;
            let call = astNode(t, id);
            for (let i = 0; i < call.count; i++) {
                let arg = astAt(t, id, i);
                if (arg.field != "arguments") { continue; }
                let value = stagedScalar(a, arg.child, env, fuel, depth + 1);
                nested.put(params.getOr(n, 0), value);
                n++;
            }
            if (n == params.size() && kindOf(t, stmt) == "ReturnStmt") {
                return stagedScalar(a, childOf(t, stmt, "value"), nested, fuel, depth + 1);
            }
        }
    }
    report(a, id, "Unsupported bootstrap compile-time expression: " + kind);
    return 0;
}

func checkStages(a: Analysis) -> Void {
    let t = a.tree;
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        let body = childOf(t, fn, "body");
        if (body == 0 || hasModifier(t, fn, "comptime")) { continue; }
        astWalk(t, body, (id: Int) => checkStageUse(a, id));
        if (a.issues.size() > 0) { return; }
    }
}

@private func checkStageUse(a: Analysis, id: Int) -> Bool {
    let operand = a.stages.inputs.getOr(id, 0);
    if (operand == 0 && kindOf(a.tree, id) == "CallExpr") {
        let fn = a.bindings.getOr(childOf(a.tree, id, "callee"), 0);
        if (fn != 0 && hasModifier(a.tree, fn, "comptime")) { operand = id; }
    }
    if (operand != 0) {
        let result = stagedScalar(a, operand, makeNodeRefs(), makeSymbols(), 0);
        a.stages.values.put(id, result);
    }
    return a.issues.size() == 0;
}
