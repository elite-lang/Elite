import compiler.sema.Shapes;
import compiler.ast.Tree;
import compiler.sema.Model;

// Int and Bool are immediate. A plain record uses a one-based index into
// immutable snapshots in this analysis, interpreted only by its checked type.
@private func saveRecord(a: Analysis, id: Int, body: Int, fields: NodeRefs) -> Int {
    if (a.issues.size() > 0) { return 0; }
    if (!a.stages.records.push(StageRecord(body, fields))) {
        report(a, id, "Cannot store compile-time record");
        return 0;
    }
    return a.stages.records.size();
}

@private func stagedRecord(a: Analysis, id: Int, decl: Int, env: NodeRefs, fuel: Symbols, depth: Int) -> Int {
    let t = a.tree;
    let body = childOf(t, decl, "body");
    let fields = makeNodeRefs();
    let call = astNode(t, id);
    let n = 0;
    for (let i = 0; i < call.count; i++) {
        let item = astAt(t, id, i);
        if (item.field != "arguments") { continue; }
        let arg = item.child;
        let slot = astAt(t, body, n);
        let field = slot.child;
        if (kindOf(t, arg) == "NamedArg") {
            field = a.bindings.getOr(arg, 0);
            arg = childOf(t, arg, "value");
        }
        let value = stagedValue(a, arg, env, fuel, depth + 1);
        if (a.issues.size() > 0) { return 0; }
        fields.put(field, value);
        n++;
    }
    return saveRecord(a, id, body, fields);
}

@private func stagedValue(a: Analysis, id: Int, env: NodeRefs, fuel: Symbols, depth: Int) -> Int {
    if (a.issues.size() > 0) { return 0; }
    if (depth >= 64 || fuel.size() >= 4096) {
        report(a, id, "Compile-time evaluation limit exceeded");
        return 0;
    }
    fuel.push(id);
    let t = a.tree;
    let kind = kindOf(t, id);
    let ty = a.types.getOr(id, "");
    if (managed(a, ty)) { report(a, id, "Compile-time managed values are unsupported"); return 0; }
    if (kind == "LambdaExpr") {
        // The body is deferred; its lexical bindings are already resolved.
        return saveRecord(a, id, id, env.clone());
    }
    if (ty != "Int" && ty != "Bool" && arrayElement(ty) == "" && fnParts(ty).size() == 0) {
        let supported = false;
        for (let i = 0; i < a.records.size(); i++) {
            if (declName(t, a.records.getOr(i, 0)) == ty) { supported = true; break; }
        }
        if (!supported) { report(a, id, "Expected a scalar or plain record compile-time value"); return 0; }
    }
    if (kind == "IntLiteral" || kind == "BoolLiteral") {
        let literal = astGet(t, id, "value");
        return Int(literal.number);
    }
    if (kind == "ListNode") {
        let list = astNode(t, id);
        let fields = makeNodeRefs();
        for (let i = 0; i < list.count; i++) {
            let item = astAt(t, id, i);
            let value = stagedValue(a, item.child, env, fuel, depth + 1);
            if (a.issues.size() > 0) { return 0; }
            fields.put(-1 - i, value);
        }
        return saveRecord(a, id, id, fields);
    }
    if (kind == "PostfixExpr") {
        return stagedUpdate(a, id, env, fuel, depth + 1);
    }
    if (kind == "MemberExpr" || kind == "IndexExpr") {
        let parent = stagedValue(a, childOf(t, id, "object"), env, fuel, depth + 1);
        if (a.issues.size() > 0) { return 0; }
        let record = a.stages.records.getOr(parent - 1, StageRecord(0, makeNodeRefs()));
        let field = stageKey(a, id, record, env, fuel, depth);
        if (a.issues.size() > 0) { return 0; }
        if (!record.fields.contains(field)) { report(a, id, "Missing compile-time field"); return 0; }
        return record.fields.getOr(field, 0);
    }
    if (kind == "Identifier") {
        let key = a.bindings.getOr(id, 0);
        if (env.contains(key)) { return env.getOr(key, 0); }
        report(a, id, "Compile-time evaluation: cannot access runtime storage");
        return 0;
    }
    if (a.stages.inputs.contains(id)) {
        return stagedValue(a, a.stages.inputs.getOr(id, 0), env, fuel, depth + 1);
    }
    if (kind == "BlockExpr") {
        // The type checker accepts only empty statement lists here.
        return stagedValue(a, childOf(t, id, "result"), env, fuel, depth + 1);
    }
    if (kind == "IfExpr") {
        let test = stagedValue(a, childOf(t, id, "condition"), env, fuel, depth + 1);
        let branch = "elseValue";
        if (test != 0) { branch = "thenValue"; }
        return stagedValue(a, childOf(t, id, branch), env, fuel, depth + 1);
    }
    if (kind == "UnaryExpr") {
        let operand = stagedValue(a, childOf(t, id, "operand"), env, fuel, depth + 1);
        let op = textOf(t, id, "op");
        if (op == "-") { return 0 - operand; }
        if (op == "!") { if (operand == 0) { return 1; } return 0; }
    }
    if (kind == "BinaryExpr") {
        let op = textOf(t, id, "op");
        let left = stagedValue(a, childOf(t, id, "left"), env, fuel, depth + 1);
        if (op == "&&" && left == 0) { return 0; }
        if (op == "||" && left != 0) { return 1; }
        let right = stagedValue(a, childOf(t, id, "right"), env, fuel, depth + 1);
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
        if (fn == 0 && textOf(t, childOf(t, id, "callee"), "name") == "len") {
            let arg = childOf(t, id, "arguments");
            if (arrayElement(a.types.getOr(arg, "")) != "") {
                let index = stagedValue(a, arg, env, fuel, depth + 1);
                if (a.issues.size() > 0) { return 0; }
                let record = a.stages.records.getOr(index - 1, StageRecord(0, makeNodeRefs()));
                let layout = astNode(t, record.body);
                return layout.count;
            }
        }
        if (kindOf(t, fn) == "StructDecl") {
            return stagedRecord(a, id, fn, env, fuel, depth);
        }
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
                let value = stagedValue(a, arg.child, env, fuel, depth + 1);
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

// Positive keys are field declarations. Negative keys encode array slots.
@private func stageKey(a: Analysis, id: Int, record: StageRecord, env: NodeRefs, fuel: Symbols, depth: Int) -> Int {
    let t = a.tree;
    if (kindOf(t, id) == "MemberExpr") { return a.bindings.getOr(childOf(t, id, "member"), 0); }
    let index = stagedValue(a, childOf(t, id, "indices"), env, fuel, depth + 1);
    let layout = astNode(t, record.body);
    if (index < 0 || index >= layout.count) { report(a, id, "Array index out of bounds"); return 0; }
    return -1 - index;
}

// Resolve indices once before evaluating the RHS. Preserve the original
// snapshots by rebuilding only the containers along this path.
@private func stagedUpdate(a: Analysis, id: Int, env: NodeRefs, fuel: Symbols, depth: Int) -> Int {
    let t = a.tree;
    let kind = kindOf(t, id);
    let op = textOf(t, id, "op");
    let target = childOf(t, id, "target");
    if (kind == "PostfixExpr") { target = childOf(t, id, "operand"); }
    let path = makeSymbols();
    while (kindOf(t, target) == "MemberExpr" || kindOf(t, target) == "IndexExpr") {
        if (depth + path.size() >= 64) { report(a, target, "Compile-time evaluation limit exceeded"); return 0; }
        path.push(target);
        target = childOf(t, target, "object");
    }
    let key = a.bindings.getOr(target, 0);
    if (kindOf(t, target) != "Identifier" || !env.contains(key)) {
        report(a, target, "Expected a compile-time local");
        return 0;
    }
    let old = env.getOr(key, 0);
    for (let i = path.size() - 1; i >= 0; i--) {
        let record = a.stages.records.getOr(old - 1, StageRecord(0, makeNodeRefs()));
        let field = stageKey(a, path.getOr(i, 0), record, env, fuel, depth + 1);
        if (a.issues.size() > 0) { return 0; }
        if (!record.fields.contains(field)) { report(a, id, "Missing compile-time field"); return 0; }
        path.set(i, field);
        old = record.fields.getOr(field, 0);
    }
    let result = 0;
    if (kind == "PostfixExpr" && op == "++") { result = old + 1; }
    else if (kind == "PostfixExpr" && op == "--") { result = old - 1; }
    else if (kind == "AssignExpr") {
        let rhs = stagedValue(a, childOf(t, id, "value"), env, fuel, depth + 1);
        if (op == "=") { result = rhs; }
        else if (op == "+=") { result = old + rhs; }
        else if (op == "-=") { result = old - rhs; }
        else if (op == "*=") { result = old * rhs; }
        else { report(a, id, "Unsupported compile-time update"); return 0; }
    } else { report(a, id, "Unsupported compile-time update"); return 0; }
    if (a.issues.size() > 0) { return 0; }
    let parents = makeSymbols();
    let root = env.getOr(key, 0);
    for (let i = path.size() - 1; i >= 0; i--) {
        parents.push(root);
        let record = a.stages.records.getOr(root - 1, StageRecord(0, makeNodeRefs()));
        root = record.fields.getOr(path.getOr(i, 0), 0);
    }
    for (let i = 0; i < path.size(); i++) {
        let parent = parents.getOr(path.size() - 1 - i, 0);
        let record = a.stages.records.getOr(parent - 1, StageRecord(0, makeNodeRefs()));
        let layout = astNode(t, record.body);
        let fields = makeNodeRefs();
        for (let j = 0; j < layout.count; j++) {
            if (fuel.size() >= 4096) { report(a, id, "Compile-time evaluation limit exceeded"); return 0; }
            fuel.push(id);
            let slot = astAt(t, record.body, j);
            let field = slot.child;
            if (layout.kind == "ListNode") { field = -1 - j; }
            fields.put(field, record.fields.getOr(field, 0));
        }
        fields.put(path.getOr(i, 0), result);
        result = saveRecord(a, id, record.body, fields);
    }
    env.put(key, result);
    return old;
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
    if (kind == "DeferStmt") { report(a, id, "Compile-time defer is unsupported"); return next; }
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
        return StageFlow("return", stagedValue(a, childOf(t, id, "value"), env, fuel, depth + 1));
    }
    if (kind == "VarDecl" || kind == "ConstDecl") {
        let init = childOf(t, id, "initializer");
        if (init == 0) { report(a, id, "Expected a compile-time initializer"); return next; }
        env.put(id, stagedValue(a, init, env, fuel, depth + 1));
        return next;
    }
    if (kind == "ExprStmt") {
        stagedUpdate(a, childOf(t, id, "expression"), env, fuel, depth + 1);
        return next;
    }
    if (kind == "IfStmt") {
        let test = stagedValue(a, childOf(t, id, "condition"), env, fuel, depth + 1);
        let branch = "elseBranch";
        if (test != 0) { branch = "thenBranch"; }
        return stagedStatement(a, childOf(t, id, branch), env, fuel, depth + 1);
    }
    if (kind == "BreakStmt" || kind == "ContinueStmt") { return StageFlow(kind, 0); }
    if (kind == "WhileStmt" || kind == "ForStmt") {
        if (kind == "ForStmt") { stagedStatement(a, childOf(t, id, "init"), env, fuel, depth + 1); }
        while (a.issues.size() == 0) {
            if (stagedValue(a, childOf(t, id, "condition"), env, fuel, depth + 1) == 0) { break; }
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
    if (operand == 0 && a.stages.ir.frozenTargets.contains(id)) { operand = id; }
    if (operand == 0 && kindOf(a.tree, id) == "CallExpr") {
        let fn = a.bindings.getOr(childOf(a.tree, id, "callee"), 0);
        if (fn != 0 && hasModifier(a.tree, fn, "comptime")) { operand = id; }
    }
    if (operand != 0) {
        let result = stagedValue(a, operand, makeNodeRefs(), makeSymbols(), 0);
        if (a.issues.size() != 0) { return false; }
        if (fnParts(a.types.getOr(id, "")).size() != 0) {
            let closure = a.stages.records.getOr(result - 1, StageRecord(0, makeNodeRefs()));
            if (kindOf(a.tree, closure.body) != "LambdaExpr") {
                report(a, id, "Expected a compile-time closure");
                return false;
            }
            a.stages.closures.push(id);
        }
        a.stages.values.put(id, result);
    }
    return a.issues.size() == 0;
}
