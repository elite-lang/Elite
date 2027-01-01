import compiler.sema.Shapes;
import compiler.ast.Tree;
import compiler.sema.Model;
import compiler.source;
import compiler.ir.lowering;
import compiler.analysis;

// All symbols, including overload targets, are declaration IDs in the B6 arena.
struct Projection {
    let model: Analysis;
    let file: SourceFile;
    let events: Events;
    let actions: Symbols;
}

@private func emit(p: Projection, id: Int, op: String, arg: Int = 0) -> Void {
    let node = astNode(p.model.tree, id);
    let pos = locate(p.file, node.span.begin);
    if (!p.events.push(Event(op, arg, FlowLocation(pos.line, pos.column)))) {
        report(p.model, id, "Cannot allocate scalar event");
    }
}

@private func operation(op: String) -> String {
    if (op == "+" || op == "+=" || op == "++") { return "Add"; }
    if (op == "-" || op == "-=" || op == "--") { return "Subtract"; }
    if (op == "*" || op == "*=") { return "Multiply"; }
    if (op == "<") { return "Less"; }
    if (op == "<=") { return "LessEqual"; }
    if (op == ">") { return "Greater"; }
    if (op == ">=") { return "GreaterEqual"; }
    if (op == "==") { return "Equal"; }
    if (op == "!=") { return "NotEqual"; }
    return "";
}

@private func scalar(a: Analysis, id: Int) -> String {
    let ty = a.types.getOr(id, "");
    if (!flowValueType(ty)) { report(a, id, "Expected Int or Bool, got " + ty); }
    return ty;
}

@private func expression(p: Projection, id: Int) -> Void {
    let a = p.model;
    if (a.issues.size() != 0) { return; }
    let t = a.tree;
    let node = astNode(t, id);
    let kind = node.kind;
    let ty = scalar(a, id);
    if (kind == "IntLiteral" || kind == "BoolLiteral") {
        let literal = astGet(t, id, "value");
        if (kind == "IntLiteral") { emit(p, id, "int", Int(literal.number)); }
        else { emit(p, id, "bool", Int(literal.number)); }
        return;
    }
    let binding = a.bindings.getOr(id, 0);
    if (kind == "Identifier" && binding != 0) {
        if (kindOf(t, binding) == "FunctionDecl") {
            emit(p, id, "arity");
            emit(p, id, "closure" + ty, binding);
        } else { emit(p, id, "read", binding); }
        return;
    }
    if (kind == "LambdaExpr") {
        let slots = a.captures.getOr(id, makeSymbols());
        for (let i = 0; i < slots.size(); i++) { emit(p, id, "read", slots.getOr(i, 0)); }
        emit(p, id, "arity", slots.size());
        emit(p, id, "closure" + ty, id);
        return;
    }
    if (kind == "BlockExpr") { expression(p, childOf(t, id, "result")); return; }
    if (kind == "IfExpr") {
        expression(p, childOf(t, id, "condition"));
        emit(p, id, "if");
        expression(p, childOf(t, id, "thenValue"));
        emit(p, id, "else");
        expression(p, childOf(t, id, "elseValue"));
        emit(p, id, "end");
        return;
    }
    if (kind == "CallExpr") {
        let callee = childOf(t, id, "callee");
        let fn = a.bindings.getOr(callee, 0);
        let direct = fn != 0 && kindOf(t, fn) == "FunctionDecl";
        if (!direct) { expression(p, callee); }
        let count = 0;
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.field == "arguments") {
                expression(p, item.child);
                count++;
            }
        }
        if (direct && count != parameters(t, fn).size()) {
            report(a, id, "Scalar calls require all arguments");
            return;
        }
        emit(p, id, "arity", count);
        if (direct) { emit(p, id, "call" + ty, fn); }
        else { emit(p, id, "indirect" + ty); }
        return;
    }
    let op = textOf(t, id, "op");
    let code = operation(op);
    if (kind == "UnaryExpr" && (op == "!" || op == "-" || op == "+")) {
        if (op == "-") { emit(p, id, "int", 0); }
        expression(p, childOf(t, id, "operand"));
        if (op == "-") { emit(p, id, "Subtract"); }
        if (op == "!") { emit(p, id, "bool", 0); emit(p, id, "Equal"); }
        return;
    }
    if (kind == "BinaryExpr") {
        expression(p, childOf(t, id, "left"));
        let rhs = childOf(t, id, "right");
        if (op == "&&" || op == "||") {
            emit(p, id, "if");
            if (op == "&&") { expression(p, rhs); } else { emit(p, id, "bool", 1); }
            emit(p, id, "else");
            if (op == "||") { expression(p, rhs); } else { emit(p, id, "bool", 0); }
            emit(p, id, "end");
            return;
        }
        if (code == "") { report(a, id, "Unsupported scalar operator " + op); return; }
        expression(p, rhs);
        emit(p, id, code);
        return;
    }
    if (kind == "AssignExpr" || kind == "PostfixExpr") {
        let target = childOf(t, id, "target");
        if (kind == "PostfixExpr") { target = childOf(t, id, "operand"); }
        let slot = a.bindings.getOr(target, 0);
        if (slot == 0 || (op != "=" && code == "")) { report(a, id, "Unsupported scalar update"); return; }
        // A postfix expression leaves the old value underneath the update.
        if (kind == "PostfixExpr") { emit(p, id, "read", slot); }
        if (op != "=") { emit(p, id, "read", slot); }
        if (kind == "PostfixExpr") { emit(p, id, "int", 1); }
        else { expression(p, childOf(t, id, "value")); }
        if (op != "=") { emit(p, id, code); }
        emit(p, id, "write", slot);
        if (kind == "AssignExpr") { emit(p, id, "read", slot); }
        return;
    }
    report(a, id, "Unsupported scalar expression " + kind);
}

@private func cleanups(p: Projection, base: Int) -> Void {
    for (let i = p.actions.size(); i > base; i--) {
        let action = p.actions.getOr(i - 1, 0);
        expression(p, action);
        emit(p, action, "discard");
    }
}

@private func statement(p: Projection, id: Int, loop: Int, loopBase: Int) -> Void {
    let a = p.model;
    if (a.issues.size() != 0) { return; }
    let t = a.tree;
    let node = astNode(t, id);
    let kind = node.kind;
    if (kind == "Block") {
        let base = p.actions.size();
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            statement(p, item.child, loop, loopBase);
        }
        if (p.actions.size() > base) {
            emit(p, id, "fallthrough");
            cleanups(p, base);
            emit(p, id, "finish");
            while (p.actions.size() > base) { p.actions.removeAt(p.actions.size() - 1); }
        }
    } else if (kind == "DeferStmt") {
        let action = childOf(t, id, "action");
        if (!p.actions.push(childOf(t, action, "expression"))) { report(a, id, "Cannot register cleanup"); }
    } else if (kind == "ReturnStmt") {
        expression(p, childOf(t, id, "value"));
        cleanups(p, 0);
        emit(p, id, "return");
    } else if (kind == "VarDecl" || kind == "ConstDecl") {
        let init = childOf(t, id, "initializer");
        if (init == 0) { report(a, id, "Scalar locals require an initializer"); return; }
        scalar(a, id);
        expression(p, init);
        emit(p, id, "write", id);
    } else if (kind == "ExprStmt") {
        expression(p, childOf(t, id, "expression"));
        emit(p, id, "discard");
    } else if (kind == "IfStmt") {
        expression(p, childOf(t, id, "condition"));
        emit(p, id, "if");
        statement(p, childOf(t, id, "thenBranch"), loop, loopBase);
        emit(p, id, "else");
        let other = childOf(t, id, "elseBranch");
        if (other != 0) { statement(p, other, loop, loopBase); }
        emit(p, id, "end");
    } else if (kind == "WhileStmt" || kind == "ForStmt") {
        if (kind == "ForStmt") { statement(p, childOf(t, id, "init"), loop, loopBase); }
        emit(p, id, "While", id);
        expression(p, childOf(t, id, "condition"));
        emit(p, id, "body");
        statement(p, childOf(t, id, "body"), id, p.actions.size());
        emit(p, id, "step");
        if (kind == "ForStmt") {
            expression(p, childOf(t, id, "step"));
            emit(p, id, "discard");
        }
        emit(p, id, "back", id);
    } else if (kind == "BreakStmt" || kind == "ContinueStmt") {
        cleanups(p, loopBase);
        emit(p, id, kind, loop);
    } else { report(a, id, "Unsupported scalar statement " + kind); }
}

func sourceFunction(a: Analysis, index: Int) -> Int {
    if (index < a.functions.size()) { return a.functions.getOr(index, 0); }
    return a.captures.keyOr(index - a.functions.size(), 0);
}

func lowerSource(a: Analysis, files: SourceFiles, program: ScalarProgram) -> FlowCheck {
    let streams = makeEventStreams();
    let t = a.tree;
    let named = a.functions.size();
    for (let i = 0; i < named + a.captures.size() && a.issues.size() == 0; i++) {
        let fn = sourceFunction(a, i);
        let file = files.getOr(fileOf(t, fn) - 1, SourceFile("", "", 0, makeLineStarts(), false));
        let p = Projection(a, file, makeEvents(), makeSymbols());
        let result = annotation(t, fn, "result");
        let body = childOf(t, fn, "body");
        if (i >= named) {
            let parts = fnParts(a.types.getOr(fn, ""));
            result = parts.getOr(parts.size() - 1, "");
        }
        if (body == 0 || !flowValueType(result)) {
            report(a, fn, "Expected a scalar function definition");
            break;
        }
        emit(p, fn, result, fn);
        let slots = a.captures.getOr(fn, makeSymbols());
        for (let j = 0; j < slots.size(); j++) {
            let slot = slots.getOr(j, 0);
            emit(p, fn, "param" + scalar(a, slot), slot);
        }
        let params = parameters(t, fn);
        for (let j = 0; j < params.size(); j++) {
            let param = params.getOr(j, 0);
            emit(p, param, "param" + scalar(a, param), param);
        }
        if (i < named) { statement(p, body, 0, 0); }
        else {
            expression(p, body);
            emit(p, body, "return");
        }
        if (!streams.push(p.events)) { report(a, fn, "Cannot allocate scalar function"); }
    }
    if (a.issues.size() != 0) {
        let issue = a.issues.getOr(0, Issue(0, ""));
        return FlowCheck(false, -1, -1, issue.message, 0);
    }
    return lowerEvents(streams, program);
}
