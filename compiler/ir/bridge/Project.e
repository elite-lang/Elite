import library.compiler.ir;

// A compile-time handle cannot escape into the bootstrap executable. Project
// only scalar events, with context-local binding IDs and source positions.
@comptime func event(n: IRNode, op: String, argument: Int) -> String {
    return op + " " + irConstant(argument).integerText + " " +
        irConstant(n.line).integerText + " " + irConstant(n.column).integerText + "\n";
}

@comptime func scalarName(t: Type) -> String {
    if (sameType(t, Int)) { return "Int"; }
    if (sameType(t, Bool)) { return "Bool"; }
    return syntaxError("Flow requires Int or Bool");
}

@comptime func projectValue(n: IRNode) -> String {
    let ty = scalarName(n.type);
    if (n.kind == "IntegerConstant") { return event(n, "int", n.value); }
    if (n.kind == "BoolConstant") {
        if (n.value) { return event(n, "bool", 1); }
        return event(n, "bool", 0);
    }
    if (n.kind == "DirectCallExpr") {
        let call = irCall(n);
        let text = "";
        for (let i = 0; i < call.argumentCount; i++) {
            text = text + projectValue(irArgument(call, i));
        }
        return text + event(n, "arity", call.argumentCount) + event(n, "call" + ty, n.bindingId);
    }
    if (n.kind == "PostfixExpr") {
        return event(n, "read", n.target.bindingId) + projectUpdate(n);
    }
    if (n.kind == "AssignExpr") {
        return projectUpdate(n) + event(n, "read", n.target.bindingId);
    }
    if (n.kind == "LoadExpr") {
        if (n.place.kind != "LocalRefExpr" && n.place.kind != "ParameterRefExpr") {
            return syntaxError("Flow requires a local or parameter load");
        }
        return event(n, "read", n.place.bindingId);
    }
    if (n.kind == "UnaryExpr") {
        if (n.operation == "Length") { return syntaxError("Flow does not support Length"); }
        return projectValue(n.operand) + event(n, n.operation, 0);
    }
    if (n.kind == "BinaryExpr" || n.kind == "CompareExpr") {
        return projectValue(n.left) + projectValue(n.right) + event(n, n.operation, 0);
    }
    if (n.kind == "BlockExpr") {
        return projectBlock(n.body) + projectValue(n.result) + projectCleanups(n.body);
    }
    if (n.kind == "ConditionalExpr") {
        return projectValue(n.condition) + event(n, "if", 0) + projectValue(n.thenValue) +
            event(n, "else", 0) + projectValue(n.elseValue) + event(n, "end", 0);
    }
    if (n.kind == "LogicalExpr") {
        let rhs = projectValue(n.right);
        let yes = rhs;
        let no = event(n, "bool", 0);
        if (n.operation == "Or") { yes = event(n, "bool", 1); no = rhs; }
        return projectValue(n.left) + event(n, "if", 0) + yes + event(n, "else", 0) + no + event(n, "end", 0);
    }
    return syntaxError("Unsupported Flow expression: " + n.kind);
}

@comptime func projectUpdate(n: IRNode) -> String {
    if (n.kind != "AssignExpr" && n.kind != "PostfixExpr") {
        return syntaxError("Expected an assignment or postfix update");
    }
    if (n.target.kind != "LocalRefExpr") { return syntaxError("Flow expects a local store"); }
    let id = n.target.bindingId;
    if (n.kind == "AssignExpr") { return projectValue(n.storedValue) + event(n, "write", id); }
    return event(n, "read", id) + event(n, "int", 1) + event(n, n.operation, 0) + event(n, "write", id);
}

@comptime func projectCleanups(n: IRNode) -> String {
    let result = "";
    for (let i = 0; i < n.cleanupCount; i++) {
        result = result + projectStatement(n.cleanup(i).action);
    }
    return result;
}

@comptime func projectBlock(n: IRNode) -> String {
    let result = "";
    for (let i = 0; i < n.statementCount; i++) {
        result = result + projectStatement(n.statement(i));
    }
    return result;
}

@comptime func projectStatement(n: IRNode) -> String {
    if (n.kind == "CleanupStmt") { return ""; }
    if (n.kind == "BlockStmt") {
        let body = projectBlock(n);
        if (n.cleanupCount == 0) { return body; }
        // Only execute normal cleanups when an arm reaches the end of this block.
        return body + event(n, "fallthrough", 0) + projectCleanups(n) + event(n, "finish", 0);
    }
    if (n.kind == "ReturnStmt") {
        return projectValue(irReturnValue(n)) + projectCleanups(n) + event(n, "return", 0);
    }
    if (n.kind == "VariableDeclStmt") {
        if (!n.hasInitializer) { return syntaxError("Flow requires initialized locals"); }
        return projectValue(n.initializer) + event(n, "write", n.bindingId);
    }
    if (n.kind == "ExprStmt") {
        if (n.expression.kind == "DirectCallExpr") {
            return projectValue(n.expression) + event(n, "discard", 0);
        }
        return projectUpdate(n.expression);
    }
    if (n.kind == "BreakStmt" || n.kind == "ContinueStmt") {
        return projectCleanups(n) + event(n, n.kind, n.bindingId);
    }
    if (n.kind == "ForStmt" || n.kind == "WhileStmt") {
        let init = "";
        let step = "";
        if (n.kind == "ForStmt") {
            init = projectStatement(n.init);
            step = projectUpdate(n.step);
        }
        let before = "";
        if (n.test == "While") { before = projectValue(n.condition); }
        else { step = projectValue(n.condition); }
        return init + event(n, n.test, n.bindingId) + before + event(n, "body", 0) +
            projectStatement(n.body) + event(n, "step", 0) + step + event(n, "back", n.bindingId);
    }
    if (n.kind == "IfStmt") {
        let other = "";
        if (n.hasElseBranch) { other = projectStatement(n.elseBranch); }
        return projectValue(n.condition) + event(n, "if", 0) + projectStatement(n.thenBranch) +
            event(n, "else", 0) + other + event(n, "end", 0);
    }
    return syntaxError("Unsupported Flow statement: " + n.kind);
}

struct FlowProjection { let text: String; let node: IRNode; }
func projectFlow(n: IRNode) -> FlowProjection {
    let fn = irFunction(n);
    let text = event(n, scalarName(fn.result), n.bindingId);
    for (let i = 0; i < fn.parameterCount; i++) {
        let kind = scalarName(n.parameterType(i));
        text = text + event(n, "param" + kind, n.parameterId(i));
    }
    return FlowProjection(text + projectStatement(irBody(fn)), n);
}

// Entry first, then each statically bound direct dependency once. A blank
// line separates complete projections; individual events always occupy a line.
struct ProgramProjection {
    let entry: IRNode;
    let text: String;
    let count: Int;
}

func projectProgram(entry: IRNode) -> ProgramProjection {
    let functions = entry.directCallClosure;
    let text = "";
    for (let i = 0; i < functions.length; i++) {
        let part = projectFlow(functions[i]);
        if (i != 0) { text = text + "\n"; }
        text = text + part.text;
    }
    return ProgramProjection(entry, text, functions.length);
}
