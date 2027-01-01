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
