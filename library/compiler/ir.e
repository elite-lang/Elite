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

// Unbound calls have an empty target. Generic calls keep the declared
// signature and expose the instantiated result separately.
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
    return fn.node.body;
}

func irReturnValue(stmt: IRNode) -> IRNode {
    if (stmt.kind != "ReturnStmt" || !stmt.hasResult) {
        return syntaxError("Expected an IR return with a value");
    }
    return stmt.result;
}

func irCall(n: IRNode) -> IRCallInfo {
    if (!n.isCall) { return syntaxError("irCall expects a call"); }
    if (!n.hasBinding) {
        return IRCallInfo(n, "", n.signature, n.type, n.argumentCount);
    }
    return IRCallInfo(n, n.name, n.signature, n.type, n.argumentCount);
}

// Arguments include the receiver, but exclude the callee and type descriptor.
func irArgument(call: IRCallInfo, index: Int) -> IRNode {
    return call.node.argument(index);
}

func replaceIR(fn: IRFunctionInfo, old: IRNode, next: IRNode) -> IRFunctionInfo {
    return irFunction(fn.node.replacing(old, next));
}

// Blocks keep ordinary statements separate from fallthrough cleanups.
// Jump and return nodes expose their exit actions through the same cleanup API.
func irStatement(block: IRNode, index: Int) -> IRNode {
    return block.statement(index);
}

func irCleanup(n: IRNode, index: Int) -> IRNode {
    return n.cleanup(index);
}

struct IRIfInfo {
    let node: IRNode;
    let condition: IRNode;
    let thenBranch: IRNode;
    let hasElseBranch: Bool;
}

func irIf(n: IRNode) -> IRIfInfo {
    if (n.kind != "IfStmt") { return syntaxError("irIf expects an if statement"); }
    return IRIfInfo(n, n.condition, n.thenBranch, n.hasElseBranch);
}

func irElse(branch: IRIfInfo) -> IRNode {
    if (!branch.hasElseBranch) { return syntaxError("IR if has no else branch"); }
    return branch.node.elseBranch;
}

// ForStmt also exposes init and step. An unconditional loop has no test.
struct IRLoopInfo {
    let node: IRNode;
    let body: IRNode;
    let test: String;
    let hasCondition: Bool;
}

func irLoop(n: IRNode) -> IRLoopInfo {
    if (n.kind == "LoopStmt") { return IRLoopInfo(n, n.body, "", false); }
    if (n.kind != "WhileStmt" && n.kind != "ForStmt") {
        return syntaxError("irLoop expects a loop");
    }
    return IRLoopInfo(n, n.body, n.test, true);
}

func irLoopCondition(loop: IRLoopInfo) -> IRNode {
    if (!loop.hasCondition) { return syntaxError("Unconditional IR loop"); }
    return loop.node.condition;
}

// Switch statements and match statements/expressions share the same arm API.
struct IRCaseInfo {
    let node: IRNode;
    let index: Int;
    let isDefault: Bool;
    let body: IRNode;
}

func irCase(n: IRNode, index: Int) -> IRCaseInfo {
    return IRCaseInfo(n, index, n.isDefaultCase(index), n.caseBody(index));
}

func irPattern(arm: IRCaseInfo) -> IRNode {
    return arm.node.casePattern(arm.index);
}

struct IRExpressionInfo {
    let node: IRNode;
    let valueType: Type;
    let isPlace: Bool;
    let writable: Bool;
    let isConstant: Bool;
}

func irExpression(n: IRNode) -> IRExpressionInfo {
    if (!n.isExpression) { return syntaxError("Expected an IR expression"); }
    return IRExpressionInfo(n, n.type, n.isPlace, n.writable, n.isConstant);
}

struct IRUnaryInfo {
    let node: IRNode;
    let operation: String;
    let operand: IRNode;
}

func irUnary(n: IRNode) -> IRUnaryInfo {
    return IRUnaryInfo(n, n.operation, n.operand);
}

struct IRBinaryInfo {
    let node: IRNode;
    let operation: String;
    let left: IRNode;
    let right: IRNode;
}

func irBinary(n: IRNode) -> IRBinaryInfo {
    return IRBinaryInfo(n, n.operation, n.left, n.right);
}

func foldIRInt(n: IRNode) -> IRNode {
    return evalIRInt(n, n.newFrame);
}

func evalIRInt(n: IRNode, env: IRFrame) -> IRNode {
    if (!n.hasType || !sameType(n.type, Int)) {
        return syntaxError("foldIRInt expects an Int expression");
    }
    return evalIRScalar(n, env);
}

func evalIRScalar(n: IRNode, env: IRFrame) -> IRNode {
    if (!sameType(n.type, Int) && !sameType(n.type, Bool)) {
        return syntaxError("Expected an Int or Bool expression");
    }
    if (n.kind == "ConditionalExpr") {
        if (evalIRCondition(n.condition, env).value) { return evalIRScalar(n.thenValue, env); }
        return evalIRScalar(n.elseValue, env);
    }
    if (n.kind == "BlockExpr") {
        let flow = execIRBlock(n.body, env);
        if (flow.action != "next") { return syntaxError("Unexpected control transfer in IR expression"); }
        let result = evalIRScalar(n.result, env);
        let cleaned = execIRCleanups(n.body, env);
        return result;
    }
    if (n.kind == "IntegerConstant" || n.kind == "BoolConstant") { return n; }
    if (n.kind == "AssignExpr") { return execIRExpression(n, env); }
    if (n.kind == "PostfixExpr") {
        let old = env.readIR(n.target);
        if (n.operation == "Add") {
            let stored = env.writeIR(n.target, irConstant(old.value + 1));
        } else {
            let stored = env.writeIR(n.target, irConstant(old.value - 1));
        }
        return old;
    }
    if (n.kind == "LoadExpr") { return env.readIR(n.place); }
    if (n.kind == "DirectCallExpr") {
        return invokeIRScalar(irFunction(n.callee), irCall(n), env);
    }
    if (sameType(n.type, Bool)) { return evalIRPredicate(n, env); }
    if (n.kind == "UnaryExpr") {
        let v = evalIRInt(n.operand, env).value;
        if (n.operation == "Negate") { return irConstant(-v); }
        if (n.operation == "Complement") { return irConstant(~v); }
    }
    if (n.kind != "BinaryExpr") {
        return syntaxError("Unsupported foldIRInt node: " + n.kind);
    }
    let left = evalIRScalar(n.left, env);
    let right = evalIRScalar(n.right, env);
    let a = left.value;
    let b = right.value;
    let op = n.operation;
    if (op == "Add") { return irConstant(a + b); }
    if (op == "Subtract") { return irConstant(a - b); }
    if (op == "Multiply") { return irConstant(a * b); }
    if (op == "Divide") { return irConstant(a / b); }
    if (op == "Remainder") { return irConstant(a % b); }
    if (op == "BitAnd") { return irConstant(a & b); }
    if (op == "BitOr") { return irConstant(a | b); }
    if (op == "BitXor") { return irConstant(a ^ b); }
    if (op == "ShiftLeft") { return irConstant(a << b); }
    if (op == "ShiftRight") { return irConstant(a >> b); }
    // Power is an optional syntax extension, so use core operators here.
    if (op == "Power") {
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
    if (!sameType(n.type, Bool)) { return syntaxError("Expected a Bool expression"); }
    return evalIRScalar(n, env);
}

func evalIRPredicate(n: IRNode, env: IRFrame) -> IRNode {
    if (n.kind == "LogicalExpr") {
        let lhs = evalIRCondition(n.left, env);
        if (lhs.value == (n.operation == "Or")) { return lhs; }
        return evalIRCondition(n.right, env);
    }
    if (n.kind == "UnaryExpr") {
        if (n.operation != "Not") { return syntaxError("Expected logical negation"); }
        let operand = evalIRCondition(n.operand, env);
        return irConstant(!operand.value);
    }
    if (n.kind != "CompareExpr") {
        return syntaxError("Unsupported Bool expression");
    }
    let left = evalIRScalar(n.left, env);
    let right = evalIRScalar(n.right, env);
    let a = left.value;
    let b = right.value;
    let op = n.operation;
    if (op == "Equal") { return irConstant(a == b); }
    if (op == "NotEqual") { return irConstant(a != b); }
    if (op == "Less") { return irConstant(a < b); }
    if (op == "LessEqual") { return irConstant(a <= b); }
    if (op == "Greater") { return irConstant(a > b); }
    if (op == "GreaterEqual") { return irConstant(a >= b); }
    return syntaxError("Unsupported IR comparison");
}

// The payload is a constant on return and the jump node on break/continue.
struct IRFlow {
    let action: String;
    let payload: IRNode;
}

// Statement assignments may have Void type. Discard the result after the write.
func execIRExpression(expr: IRNode, env: IRFrame) -> IRNode {
    if (expr.kind == "AssignExpr") {
        let value = evalIRScalar(expr.storedValue, env);
        return env.writeIR(expr.target, value);
    }
    return evalIRScalar(expr, env);
}

func execIRLoop(loop: IRNode, env: IRFrame) -> IRFlow {
    let counted = loop.kind == "ForStmt";
    if (counted) {
        let init = execIRStmt(loop.init, env);
        if (init.action != "next") { return init; }
    }
    let mode = loop.test;
    while (true) {
        if (mode == "While") {
            let before = evalIRCondition(loop.condition, env);
            if (!before.value) { break; }
        }
        let flow = execIRStmt(loop.body, env);
        if (flow.action == "return") { return flow; }
        if (flow.action != "next") {
            if (!flow.payload.sameBinding(loop)) { return flow; }
            if (flow.action == "break") { break; }
        }
        // A continue still runs the for step or the post-test.
        if (counted) { let step = execIRExpression(loop.step, env); }
        if (mode != "While") {
            let after = evalIRCondition(loop.condition, env);
            if (after.value == (mode == "DoUntil")) { break; }
        }
    }
    return IRFlow("next", loop);
}

// Registration is inert. Each exit carries its own ordered snapshot.
func execIRCleanups(exit: IRNode, env: IRFrame) -> IRNode {
    for (let i = 0; i < exit.cleanupCount; i++) {
        let flow = execIRStmt(exit.cleanup(i).action, env);
        if (flow.action != "next") { return syntaxError("Unexpected transfer from IR cleanup"); }
    }
    return exit;
}

func execIRBlock(block: IRNode, env: IRFrame) -> IRFlow {
    for (let i = 0; i < block.statementCount; i++) {
        let flow = execIRStmt(block.statement(i), env);
        if (flow.action != "next") { return flow; }
    }
    return IRFlow("next", block);
}

func execIRStmt(stmt: IRNode, env: IRFrame) -> IRFlow {
    let kind = stmt.kind;
    if (kind == "CleanupStmt") { return IRFlow("next", stmt); }
    if (kind == "BlockStmt") {
        let flow = execIRBlock(stmt, env);
        if (flow.action != "next") { return flow; }
        return IRFlow("next", execIRCleanups(stmt, env));
    }
    if (kind == "ReturnStmt") {
        let result = evalIRScalar(irReturnValue(stmt), env);
        let cleaned = execIRCleanups(stmt, env);
        return IRFlow("return", result);
    }
    if (kind == "VariableDeclStmt") {
        if (!sameType(stmt.type, Int) && !sameType(stmt.type, Bool)) {
            return syntaxError("Expected an Int or Bool local");
        }
        if (!stmt.hasInitializer) { return IRFlow("next", env.declareIR(stmt)); }
        let value = evalIRScalar(stmt.initializer, env);
        return IRFlow("next", env.writeIR(stmt, value));
    }
    if (kind == "ExprStmt") { return IRFlow("next", execIRExpression(stmt.expression, env)); }
    if (kind == "IfStmt") {
        let condition = evalIRCondition(stmt.condition, env);
        if (condition.value) { return execIRStmt(stmt.thenBranch, env); }
        if (stmt.hasElseBranch) { return execIRStmt(stmt.elseBranch, env); }
        return IRFlow("next", stmt);
    }
    if (kind == "ForStmt" || kind == "WhileStmt") { return execIRLoop(stmt, env); }
    if (kind == "BreakStmt") { return IRFlow("break", execIRCleanups(stmt, env)); }
    if (kind == "ContinueStmt") { return IRFlow("continue", execIRCleanups(stmt, env)); }
    return syntaxError("Unsupported foldIRCallInt statement: " + kind);
}

func foldIRCallInt(fn: IRFunctionInfo, call: IRCallInfo) -> IRNode {
    if (!sameType(fn.result, Int)) { return syntaxError("Expected an Int function"); }
    return invokeIRScalar(fn, call, call.node.newFrame);
}

func invokeIRScalar(fn: IRFunctionInfo, call: IRCallInfo, caller: IRFrame) -> IRNode {
    if (call.node.kind != "DirectCallExpr" || !call.node.sameBinding(fn.node)) {
        return syntaxError("IR call target does not match function");
    }
    if ((!sameType(fn.result, Int) && !sameType(fn.result, Bool)) || fn.parameterCount != call.argumentCount) {
        return syntaxError("Expected an Int or Bool function with matching arguments");
    }
    let env = fn.node.newFrame;
    for (let i = 0; i < fn.parameterCount; i++) {
        let arg = evalIRScalar(irArgument(call, i), caller);
        let bound = env.bindIR(i, arg);
    }
    let result = execIRStmt(irBody(fn), env);
    if (result.action == "return") { return result.payload; }
    return syntaxError("Expected a scalar return");
}
