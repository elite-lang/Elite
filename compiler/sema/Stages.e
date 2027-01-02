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
    if (kind == "BlockExpr") {
        // The type checker accepts only empty statement lists here.
        return stagedScalar(a, childOf(t, id, "result"), env, fuel, depth + 1);
    }
    if (kind == "IfExpr") {
        let test = stagedScalar(a, childOf(t, id, "condition"), env, fuel, depth + 1);
        let branch = "elseValue";
        if (test != 0) { branch = "thenValue"; }
        return stagedScalar(a, childOf(t, id, branch), env, fuel, depth + 1);
    }
    if (kind == "UnaryExpr") {
        let operand = stagedScalar(a, childOf(t, id, "operand"), env, fuel, depth + 1);
        let op = textOf(t, id, "op");
        if (op == "-") { return 0 - operand; }
        if (op == "!") { if (operand == 0) { return 1; } return 0; }
    }
    if (kind == "BinaryExpr") {
        let op = textOf(t, id, "op");
        let left = stagedScalar(a, childOf(t, id, "left"), env, fuel, depth + 1);
        if (op == "&&" && left == 0) { return 0; }
        if (op == "||" && left != 0) { return 1; }
        let right = stagedScalar(a, childOf(t, id, "right"), env, fuel, depth + 1);
        if (op == "&&" || op == "||") { return right; }
        if (op == "+") { return left + right; }
        if (op == "-") { return left - right; }
        if (op == "*") { return left * right; }
        if (op == "<") { if (left < right) { return 1; } return 0; }
        if (op == ">") { if (left > right) { return 1; } return 0; }
        if (op == "<=") { if (left <= right) { return 1; } return 0; }
        if (op == ">=") { if (left >= right) { return 1; } return 0; }
        if (op == "!=") { if (left != right) { return 1; } return 0; }
        if (op == "==") { if (left == right) { return 1; } return 0; }
    }
    if (kind == "CallExpr") {
        let fn = a.bindings.getOr(childOf(t, id, "callee"), 0);
        if (fn != 0 && hasModifier(t, fn, "runtime")) {
            report(a, id, "Cannot execute @runtime function at compile time: " + declName(t, fn));
            return 0;
        }
        let body = childOf(t, fn, "body");
        if (body != 0) {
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
            if (n == params.size()) {
                let flow = stagedStatement(a, body, nested, fuel, depth + 1);
                if (flow.action == "return") { return flow.value; }
                if (a.issues.size() > 0) { return 0; }
            }
        }
    }
    report(a, id, "Unsupported bootstrap compile-time expression: " + kind);
    return 0;
}

@private struct StageFlow { let action: String; let value: Int; }

// Bind by declaration, so a shadowing declaration cannot overwrite its parent.
@private func stagedUpdate(a: Analysis, id: Int, env: NodeRefs, fuel: Symbols, depth: Int) -> Void {
    let t = a.tree;
    let kind = kindOf(t, id);
    let op = textOf(t, id, "op");
    let target = childOf(t, id, "target");
    if (kind == "PostfixExpr") { target = childOf(t, id, "operand"); }
    let key = a.bindings.getOr(target, 0);
    if (kindOf(t, target) != "Identifier" || !env.contains(key)) {
        report(a, id, "Expected a compile-time local");
        return;
    }
    let old = env.getOr(key, 0);
    if (kind == "PostfixExpr" && op == "++") { env.put(key, old + 1); return; }
    if (kind == "PostfixExpr" && op == "--") { env.put(key, old - 1); return; }
    if (kind == "AssignExpr") {
        let rhs = stagedScalar(a, childOf(t, id, "value"), env, fuel, depth + 1);
        if (op == "=") { env.put(key, rhs); return; }
        if (op == "+=") { env.put(key, old + rhs); return; }
        if (op == "-=") { env.put(key, old - rhs); return; }
        if (op == "*=") { env.put(key, old * rhs); return; }
    }
    report(a, id, "Unsupported compile-time update");
}

@private func stagedStatement(a: Analysis, id: Int, env: NodeRefs, fuel: Symbols, depth: Int) -> StageFlow {
    let next = StageFlow("", 0);
    if (id == 0 || a.issues.size() > 0) { return next; }
    if (depth >= 64 || fuel.size() >= 4096) {
        report(a, id, "Compile-time evaluation limit exceeded");
        return next;
    }
    fuel.push(id);
    let t = a.tree;
    let kind = kindOf(t, id);
    if (kind == "Block") {
        let block = astNode(t, id);
        for (let i = 0; i < block.count; i++) {
            let item = astAt(t, id, i);
            let flow = stagedStatement(a, item.child, env, fuel, depth + 1);
            if (flow.action != "" || a.issues.size() > 0) { return flow; }
        }
        return next;
    }
    if (kind == "ReturnStmt") {
        return StageFlow("return", stagedScalar(a, childOf(t, id, "value"), env, fuel, depth + 1));
    }
    if (kind == "VarDecl" || kind == "ConstDecl") {
        let init = childOf(t, id, "initializer");
        if (init == 0) { report(a, id, "Expected a compile-time initializer"); return next; }
        env.put(id, stagedScalar(a, init, env, fuel, depth + 1));
        return next;
    }
    if (kind == "ExprStmt") {
        stagedUpdate(a, childOf(t, id, "expression"), env, fuel, depth + 1);
        return next;
    }
    if (kind == "IfStmt") {
        let test = stagedScalar(a, childOf(t, id, "condition"), env, fuel, depth + 1);
        let branch = "elseBranch";
        if (test != 0) { branch = "thenBranch"; }
        return stagedStatement(a, childOf(t, id, branch), env, fuel, depth + 1);
    }
    if (kind == "BreakStmt" || kind == "ContinueStmt") { return StageFlow(kind, 0); }
    if (kind == "WhileStmt" || kind == "ForStmt") {
        if (kind == "ForStmt") { stagedStatement(a, childOf(t, id, "init"), env, fuel, depth + 1); }
        while (a.issues.size() == 0) {
            if (stagedScalar(a, childOf(t, id, "condition"), env, fuel, depth + 1) == 0) { break; }
            let flow = stagedStatement(a, childOf(t, id, "body"), env, fuel, depth + 1);
            if (flow.action == "return") { return flow; }
            if (flow.action == "BreakStmt" || a.issues.size() > 0) { break; }
            if (kind == "ForStmt") { stagedUpdate(a, childOf(t, id, "step"), env, fuel, depth + 1); }
        }
        return next;
    }
    report(a, id, "Unsupported bootstrap compile-time statement: " + kind);
    return next;
}

func checkStages(a: Analysis) -> Void {
    let t = a.tree;
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        let body = childOf(t, fn, "body");
        if (body == 0 || hasModifier(t, fn, "comptime")) { continue; }
        // Each staging boundary owns its operands. Descending again would
        // eagerly evaluate calls in branches skipped by the interpreter.
        let stack = makeSymbols();
        stack.push(body);
        while (stack.size() > 0) {
            let last = stack.size() - 1;
            let id = stack.getOr(last, 0);
            stack.removeAt(last);
            if (!checkStageUse(a, id)) { return; }
            if (a.stages.values.contains(id)) { continue; }
            let node = astNode(t, id);
            for (let j = node.count; j > 0; j--) {
                let item = astAt(t, id, j - 1);
                if (item.tag == "Child") { stack.push(item.child); }
            }
        }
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
