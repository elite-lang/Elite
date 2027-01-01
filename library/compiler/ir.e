// Logical views of bound code. Keep the node for identity and lazy traversal.
struct IRNodeInfo {
    let node: IRNode;
    let kind: String;
    let line: Int;
    let column: Int;
    let childCount: Int;
}

struct IRFunctionInfo {
    let node: IRNode;
    let name: String;
    let parameterCount: Int;
    let result: Type;
    let hasBody: Bool;
}

struct IRParameterInfo {
    let name: String;
    let valueType: Type;
}

struct IRCallInfo {
    let node: IRNode;
    let target: String;
    let signature: Type;
    let result: Type;
    let argumentCount: Int;
}

func describeIR(n: IRNode) -> IRNodeInfo {
    return IRNodeInfo(n, n.kind, n.line, n.column, n.childCount);
}

func irFunction(n: IRNode) -> IRFunctionInfo {
    if (n.kind != "FunctionDecl") {
        return syntaxError("irFunction expects a function declaration");
    }
    return IRFunctionInfo(n, n.name, n.parameterCount, n.resultType, n.hasBody);
}

func irParameter(fn: IRFunctionInfo, index: Int) -> IRParameterInfo {
    return IRParameterInfo(fn.node.parameterName(index), fn.node.parameterType(index));
}

func irBody(fn: IRFunctionInfo) -> IRNode {
    if (!fn.hasBody) { return syntaxError("Expected an IR function body"); }
    return fn.node[0];
}

func irReturnValue(stmt: IRNode) -> IRNode {
    if (stmt.kind != "ReturnStmt" || !stmt.hasResult) {
        return syntaxError("Expected an IR return with a value");
    }
    return stmt[0];
}

func irCall(n: IRNode) -> IRCallInfo {
    if (n.kind != "DirectCallExpr" && n.kind != "IntrinsicCallExpr") {
        return syntaxError("irCall expects a direct call");
    }
    return IRCallInfo(n, n.name, n.signature, n.type, n.argumentCount);
}

func irArgument(call: IRCallInfo, index: Int) -> IRNode {
    if (index < 0 || index >= call.argumentCount) {
        return syntaxError("IR argument index out of bounds");
    }
    return call.node[index];
}

func replaceIR(fn: IRFunctionInfo, old: IRNode, next: IRNode) -> IRFunctionInfo {
    return irFunction(fn.node.replacing(old, next));
}

func foldIRInt(n: IRNode) -> IRNode {
    return evalIRInt(n, n.newFrame);
}

func evalIRInt(n: IRNode, env: IRFrame) -> IRNode {
    if (!n.hasType || !sameType(n.type, Int)) {
        return syntaxError("foldIRInt expects an Int expression");
    }
    if (n.kind == "IntegerConstant") { return n; }
    if (n.kind == "LoadExpr") { return env.readIR(n[0]); }
    if (n.kind == "DirectCallExpr") {
        return invokeIRInt(irFunction(n.callee), irCall(n), env);
    }
    if (n.kind == "UnaryExpr") {
        let v = evalIRInt(n[0], env).value;
        if (n.op == "-") { return irConstant(-v); }
        if (n.op == "~") { return irConstant(~v); }
    }
    if (n.kind != "BinaryExpr") {
        return syntaxError("Unsupported foldIRInt node: " + n.kind);
    }
    let left = evalIRInt(n[0], env);
    let right = evalIRInt(n[1], env);
    let a = left.value;
    let b = right.value;
    let op = n.op;
    if (op == "+") { return irConstant(a + b); }
    if (op == "-") { return irConstant(a - b); }
    if (op == "*") { return irConstant(a * b); }
    if (op == "/") { return irConstant(a / b); }
    if (op == "%") { return irConstant(a % b); }
    if (op == "&") { return irConstant(a & b); }
    if (op == "|") { return irConstant(a | b); }
    if (op == "^") { return irConstant(a ^ b); }
    if (op == "<<") { return irConstant(a << b); }
    if (op == ">>") { return irConstant(a >> b); }
    // Power is an optional syntax extension, so use core operators here.
    if (op == "**") {
        if (b < 0) { return syntaxError("negative integer exponent"); }
        let result = 1;
        while (b > 0) {
            if ((b & 1) != 0) { result = result * a; }
            a = a * a;
            b = b >> 1;
        }
        return irConstant(result);
    }
    return syntaxError("Unsupported foldIRInt operator: " + op);
}

func foldIRCondition(n: IRNode) -> IRNode {
    return evalIRCondition(n, n.newFrame);
}

func evalIRCondition(n: IRNode, env: IRFrame) -> IRNode {
    if (n.kind == "LogicalExpr") {
        let lhs = evalIRCondition(n[0], env);
        if (lhs.value == (n.op == "||")) { return lhs; }
        return evalIRCondition(n[1], env);
    }
    if (n.kind == "UnaryExpr") {
        if (n.op != "!") { return syntaxError("Expected logical negation"); }
        let operand = evalIRCondition(n[0], env);
        return irConstant(!operand.value);
    }
    if (n.kind == "BoolConstant") { return n; }
    if (n.kind != "CompareExpr") {
        return syntaxError("Expected an Int comparison or Bool constant");
    }
    let a = evalIRInt(n[0], env).value;
    let b = evalIRInt(n[1], env).value;
    let op = n.op;
    if (op == "==") { return irConstant(a == b); }
    if (op == "!=") { return irConstant(a != b); }
    if (op == "<") { return irConstant(a < b); }
    if (op == "<=") { return irConstant(a <= b); }
    if (op == ">") { return irConstant(a > b); }
    if (op == ">=") { return irConstant(a >= b); }
    return syntaxError("Unsupported IR comparison");
}

// The payload is a constant on return and the jump node on break/continue.
struct IRFlow {
    let action: String;
    let payload: IRNode;
}

func updateIRInt(expr: IRNode, env: IRFrame) -> IRNode {
    if (expr.kind == "AssignExpr") {
        let value = evalIRInt(expr[1], env);
        return env.writeIR(expr[0], value);
    }
    if (expr.kind == "PostfixExpr") {
        let old = env.readIR(expr[0]);
        if (expr.op == "++") { return env.writeIR(expr[0], irConstant(old.value + 1)); }
        return env.writeIR(expr[0], irConstant(old.value - 1));
    }
    return syntaxError("Unsupported IR update: " + expr.kind);
}

func execIRLoop(loop: IRNode, env: IRFrame) -> IRFlow {
    let counted = loop.kind == "ForStmt";
    let testIndex = 0;
    let bodyIndex = 1;
    if (counted) {
        let init = execIRStmt(loop[0], env);
        if (init.action != "next") { return init; }
        testIndex = 1;
        bodyIndex = 3;
    }
    let mode = loop.test;
    while (true) {
        if (mode == "while") {
            let before = evalIRCondition(loop[testIndex], env);
            if (!before.value) { break; }
        }
        let flow = execIRStmt(loop[bodyIndex], env);
        if (flow.action == "return") { return flow; }
        if (flow.action != "next") {
            if (!flow.payload.sameBinding(loop)) { return flow; }
            if (flow.action == "break") { break; }
        }
        // A continue still runs the for step or the post-test.
        if (counted) { let step = updateIRInt(loop[2], env); }
        if (mode != "while") {
            let after = evalIRCondition(loop[testIndex], env);
            if (after.value == (mode == "doUntil")) { break; }
        }
    }
    return IRFlow("next", loop);
}

func execIRStmt(stmt: IRNode, env: IRFrame) -> IRFlow {
    let kind = stmt.kind;
    if (kind == "BlockStmt") {
        let count = stmt.childCount;
        for (let i = 0; i < count; i++) {
            let flow = execIRStmt(stmt[i], env);
            if (flow.action != "next") { return flow; }
        }
        return IRFlow("next", stmt);
    }
    if (kind == "ReturnStmt") {
        if (stmt.childCount != 1 || !stmt.hasResult) { return syntaxError("Expected Int return without cleanup"); }
        return IRFlow("return", evalIRInt(stmt[0], env));
    }
    if (kind == "VariableDeclStmt") {
        if (!sameType(stmt.type, Int)) { return syntaxError("Expected an Int local"); }
        if (stmt.childCount == 0) { return IRFlow("next", env.declareIR(stmt)); }
        let value = evalIRInt(stmt[0], env);
        return IRFlow("next", env.writeIR(stmt, value));
    }
    if (kind == "ExprStmt") { return IRFlow("next", updateIRInt(stmt[0], env)); }
    if (kind == "IfStmt") {
        let condition = evalIRCondition(stmt[0], env);
        if (condition.value) { return execIRStmt(stmt[1], env); }
        if (stmt.childCount == 3) { return execIRStmt(stmt[2], env); }
        return IRFlow("next", stmt);
    }
    if (kind == "ForStmt" || kind == "WhileStmt") { return execIRLoop(stmt, env); }
    if (kind == "BreakStmt" && stmt.childCount == 0) { return IRFlow("break", stmt); }
    if (kind == "ContinueStmt" && stmt.childCount == 0) { return IRFlow("continue", stmt); }
    return syntaxError("Unsupported foldIRCallInt statement: " + kind);
}

func foldIRCallInt(fn: IRFunctionInfo, call: IRCallInfo) -> IRNode {
    return invokeIRInt(fn, call, call.node.newFrame);
}

func invokeIRInt(fn: IRFunctionInfo, call: IRCallInfo, caller: IRFrame) -> IRNode {
    if (call.node.kind != "DirectCallExpr" || !call.node.sameBinding(fn.node)) {
        return syntaxError("IR call target does not match function");
    }
    if (!sameType(fn.result, Int) || fn.parameterCount != call.argumentCount) {
        return syntaxError("Expected an Int function with matching arguments");
    }
    let env = fn.node.newFrame;
    for (let i = 0; i < fn.parameterCount; i++) {
        let arg = evalIRInt(irArgument(call, i), caller);
        let bound = env.bindIR(i, arg);
    }
    let result = execIRStmt(irBody(fn), env);
    if (result.action == "return") { return result.payload; }
    return syntaxError("Expected an Int return");
}
