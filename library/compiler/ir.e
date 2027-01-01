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
