import compiler.sema.Shapes;
import compiler.ast.Tree;
import compiler.sema.Model;
import compiler.source;
import compiler.ir.lowering;
import compiler.analysis;
import std.strings;

specialize FieldSlots = std.Map(String, Int);

// Source bindings and overload targets use B6 declaration IDs. Field slots are local to one function.
struct Projection {
    let model: Analysis;
    let file: SourceFile;
    let events: Events;
    let fields: FieldSlots;
    let layout: StringBuilder;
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

// Allocate synthetic bindings outside the AST ID range. Two instances
// of the same record, including nested copies, never share a field slot.
@private func fieldSlot(p: Projection, parent: Int, field: Int) -> Int {
    let key = toString(parent) + "." + toString(field);
    let slot = p.fields.getOr(key, 0);
    if (slot != 0) { return slot; }
    slot = p.model.tree.nodes.size() + 1 + p.fields.size();
    p.fields.put(key, slot);
    return slot;
}

@private func recordBody(a: Analysis, id: Int, ty: String) -> Int {
    let found = 0;
    for (let i = 0; i < a.records.size(); i++) {
        let record = a.records.getOr(i, 0);
        if (declName(a.tree, record) != ty) { continue; }
        if (found != 0) { report(a, id, "Ambiguous record layout: " + ty); return 0; }
        found = childOf(a.tree, record, "body");
    }
    if (found == 0 || astNode(a.tree, found).count == 0) {
        report(a, id, "Expected Int, Bool or nonempty plain record, got " + ty);
    }
    return found;
}

// Constructors leave all leaves on the stack in declaration order. Store
// in reverse order so that the entire RHS is evaluated before any mutation.
@private func transfer(p: Projection, id: Int, slot: Int, ty: String, op: String, depth: Int = 0) -> Int {
    let a = p.model;
    if (a.issues.size() != 0) { return 0; }
    if (heapArray(ty)) {
        if (op == "param") { emit(p, id, "paramArray", slot); }
        else if (op == "layout") { p.layout.append("P"); }
        else if (op != "width") { emit(p, id, op, slot); }
        return 1;
    }
    if (arrayElement(ty) != "") {
        let n = fixedLength(arrayShape(ty));
        let width = 0;
        if (n < 0 || n > 1024 || depth >= 64) { report(a, id, "Unsupported fixed array size"); return 0; }
        for (let i = 0; i < n && a.issues.size() == 0; i++) {
            let index = i;
            if (op == "write") { index = n - i - 1; }
            width += transfer(p, id, fieldSlot(p, slot, -index - 1), arrayElement(ty), op, depth + 1);
            if (width > 1024) { report(a, id, "Array exceeds 1024 scalar fields"); }
        }
        return width;
    }
    if (ty == "Int" || ty == "Bool") {
        if (op == "param") { emit(p, id, "param" + ty, slot); }
        else if (op == "layout") {
            let tag = "I";
            if (ty == "Bool") { tag = "B"; }
            if (!p.layout.append(tag)) { report(a, id, "Cannot allocate result layout"); }
        }
        else if (op != "width") { emit(p, id, op, slot); }
        return 1;
    }
    let body = recordBody(a, id, ty);
    if (a.issues.size() != 0) { return 0; }
    if (depth >= 64) {
        report(a, id, "Recursive or unsupported record layout: " + ty);
        return 0;
    }
    let node = astNode(a.tree, body);
    let count = 0;
    for (let i = 0; i < node.count && a.issues.size() == 0; i++) {
        let index = i;
        if (op == "write") { index = node.count - 1 - i; }
        let field = astAt(a.tree, body, index).child;
        let child = 0;
        if (op != "width" && op != "discard" && op != "layout") { child = fieldSlot(p, slot, field); }
        count += transfer(p, id, child, a.types.getOr(field, ""), op, depth + 1);
        if (count > 1024) { report(a, id, "Record exceeds 1024 scalar fields"); }
    }
    return count;
}

@private func resultKind(p: Projection, id: Int, ty: String) -> String {
    if (ty == "Int" || ty == "Bool") { return ty; }
    if (heapArray(ty)) { return "Array"; }
    p.layout.clear();
    transfer(p, id, 0, ty, "layout");
    return "Tuple:" + toString(p.layout);
}

@private func place(p: Projection, id: Int) -> Int {
    let a = p.model;
    let t = a.tree;
    let kind = kindOf(t, id);
    if (kind == "Identifier") { return a.bindings.getOr(id, 0); }
    if (kind == "MemberExpr") {
        let parent = place(p, childOf(t, id, "object"));
        let field = a.bindings.getOr(childOf(t, id, "member"), 0);
        if (field == 0) { report(a, id, "Missing record field binding"); return 0; }
        return fieldSlot(p, parent, field);
    }
    // Projecting a temporary must still evaluate all its arguments once.
    expression(p, id);
    transfer(p, id, id, a.types.getOr(id, ""), "write");
    return id;
}

@private func allocateArray(p: Projection, id: Int) -> Void {
    let t = p.model.tree;
    let node = astNode(t, id);
    let ty = p.model.types.getOr(id, "");
    if (node.kind != "NewRows" && arrayElement(ty) != "Int" && arrayElement(ty) != "Bool") {
        report(p.model, id, "Heap lowering requires Int or Bool elements"); return;
    }
    if (node.kind == "NewRows") {
        if (ty != "[[Int;];]" && ty != "[[Bool;];]") { report(p.model, id, "Expected Int or Bool rows"); return; }
        expression(p, childOf(t, id, "rows"));
        expression(p, childOf(t, id, "columns"));
        emit(p, id, "ArrayRows");
        return;
    }
    let rank = 0;
    emit(p, id, "int", 1);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field != "dimensions") { continue; }
        expression(p, item.child);
        rank++;
        let slot = fieldSlot(p, id, -rank);
        emit(p, id, "write", slot);
        emit(p, id, "read", slot);
        emit(p, id, "ArrayProduct");
    }
    emit(p, id, "int", rank);
    emit(p, id, "ArrayAlloc");
    emit(p, id, "write", id);
    for (let i = 1; i <= rank; i++) {
        emit(p, id, "read", id);
        emit(p, id, "int", i);
        emit(p, id, "read", fieldSlot(p, id, -i));
        emit(p, id, "ArrayStore");
        emit(p, id, "discard");
    }
    emit(p, id, "read", id);
}

// Evaluate each coordinate once, before the RHS. Each fixed subscript
// saves a selector for the corresponding level of the nested value.
struct ArrayPlace {
    let root: Int;
    let heap: Bool;
    let selectors: Symbols;
    let sizes: Symbols;
    let constants: Symbols;
}

@private func arrayPlace(p: Projection, id: Int) -> ArrayPlace {
    let a = p.model;
    let t = a.tree;
    let obj = childOf(t, id, "object");
    let ty = a.types.getOr(obj, "");
    let node = astNode(t, id);
    let count = node.count - 1;
    let result = ArrayPlace(0, heapArray(ty), makeSymbols(), makeSymbols(), makeSymbols());
    if (result.heap) {
        expression(p, obj);
        result.root = fieldSlot(p, id, 0);
        emit(p, id, "write", result.root);
    } else if (kindOf(t, obj) == "IndexExpr") {
        result = arrayPlace(p, obj);
    } else { result.root = place(p, obj); }
    let dims = axes(arrayShape(ty));
    let nested = count > 1 && dims.size() == 1;
    let axis = 0;
    let offset = 0;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field != "indices") { continue; }
        let extentSize = fixedLength(arrayShape(ty));
        if (!nested && count > 1) { extentSize = fixedLength(dims.getOr(axis, "")); }
        if (!result.heap && offset >= 0) {
            let index = constantInt(t, item.child, a.bindings, a.types);
            if (index.ok) { offset = offset * extentSize + index.value; }
            else { offset = -1; }
        }
        let bound = fieldSlot(p, id, -10000 - axis);
        if (result.heap) {
            emit(p, id, "read", result.root);
            let extent = 0;
            if (count > 1 && !nested) { extent = axis + 1; }
            emit(p, id, "int", extent);
            emit(p, id, "ArrayLoad");
        } else { emit(p, id, "int", extentSize); }
        emit(p, id, "write", bound);
        if (axis > 0 && !nested) {
            emit(p, id, "read", bound);
            emit(p, id, "Multiply");
        }
        expression(p, item.child);
        emit(p, id, "read", bound);
        emit(p, id, "ArrayCheck");
        if (axis > 0 && !nested) { emit(p, id, "Add"); }
        axis++;
        if (nested || axis == count) {
            let selector = fieldSlot(p, id, -axis);
            if (result.heap) {
                emit(p, id, "int", dims.size() + 1);
                emit(p, id, "Add");
            }
            emit(p, id, "write", selector);
            if (result.heap && axis < count) {
                emit(p, id, "read", result.root);
                emit(p, id, "read", selector);
                emit(p, id, "ArrayRow");
                emit(p, id, "write", result.root);
            } else {
                result.constants.push(offset);
                offset = 0;
                result.selectors.push(selector);
                result.sizes.push(fixedLength(arrayShape(ty)));
            }
            ty = arrayElement(ty);
        }
    }
    return result;
}

// A balanced choice keeps the CFG nesting logarithmic. At a leaf, update
// only the selected slot in the current state, preserving RHS side effects.
@private func fixedChoice(p: Projection, id: Int, path: ArrayPlace, root: Int, level: Int,
                          lo: Int, hi: Int, store: Bool) -> Void {
    if (hi <= lo || hi > 1024) { report(p.model, id, "Unsupported fixed array size"); return; }
    let known = path.constants.getOr(level, -1);
    if (known >= 0 || hi - lo == 1) {
        let index = lo;
        if (known >= 0) { index = known; }
        let slot = fieldSlot(p, root, -index - 1);
        if (level + 1 < path.sizes.size()) {
            fixedChoice(p, id, path, slot, level + 1, 0, path.sizes.getOr(level + 1, 0), store);
        } else {
            let ty = p.model.types.getOr(id, "");
            if (store) { transfer(p, id, slot, ty, "write"); }
            transfer(p, id, slot, ty, "read");
        }
        return;
    }
    let mid = (lo + hi) / 2;
    emit(p, id, "read", path.selectors.getOr(level, 0));
    emit(p, id, "int", mid);
    emit(p, id, "Less");
    emit(p, id, "if");
    fixedChoice(p, id, path, root, level, lo, mid, store);
    emit(p, id, "else");
    fixedChoice(p, id, path, root, level, mid, hi, store);
    emit(p, id, "end");
}

@private func accessArray(p: Projection, id: Int, path: ArrayPlace, store: Bool) -> Void {
    if (!path.heap) {
        fixedChoice(p, id, path, path.root, 0, 0, path.sizes.getOr(0, 0), store);
        return;
    }
    let ty = p.model.types.getOr(id, "");
    if (ty != "Int" && ty != "Bool" && ty != "[Int;]" && ty != "[Bool;]") { report(p.model, id, "Unsupported heap element"); return; }
    if (store) { emit(p, id, "write", id); }
    emit(p, id, "read", path.root);
    emit(p, id, "read", path.selectors.getOr(0, 0));
    if (store) {
        emit(p, id, "read", id);
        if (ty == "Bool") {
            emit(p, id, "if");
            emit(p, id, "int", 1);
            emit(p, id, "else");
            emit(p, id, "int", 0);
            emit(p, id, "end");
        }
        if (heapArray(ty)) { emit(p, id, "ArrayReplace"); }
        else { emit(p, id, "ArrayStore"); }
    } else if (heapArray(ty)) { emit(p, id, "ArrayRow"); }
    else { emit(p, id, "ArrayLoad"); }
    if (ty == "Bool") {
        emit(p, id, "int", 0);
        emit(p, id, "NotEqual");
    }
}

@private func expression(p: Projection, id: Int) -> Void {
    let a = p.model;
    if (a.issues.size() != 0) { return; }
    let t = a.tree;
    let node = astNode(t, id);
    let kind = node.kind;
    let ty = a.types.getOr(id, "");
    if (ty == "Int" && kind == "Identifier") {
        let folded = constantInt(t, id, a.bindings, a.types);
        if (folded.ok) {
            emit(p, id, "int", folded.value);
            return;
        }
    }
    if (kind == "ListNode") {
        for (let i = 0; i < node.count; i++) { expression(p, astAt(t, id, i).child); }
        return;
    }
    if (kind == "IndexExpr") {
        let path = arrayPlace(p, id);
        accessArray(p, id, path, false);
        return;
    }
    if (kind == "NewExpr" || kind == "NewRows") { allocateArray(p, id); return; }
    if (kind == "CallExpr" && callName(t, childOf(t, id, "callee")) == "len") {
        let arg = childOf(t, id, "arguments");
        let argType = a.types.getOr(arg, "");
        expression(p, arg);
        if (heapArray(argType)) {
            emit(p, id, "int", 0);
            emit(p, id, "ArrayLoad");
        } else {
            transfer(p, id, arg, argType, "discard");
            emit(p, id, "int", fixedLength(arrayShape(argType)));
        }
        return;
    }
    if (ty != "Int" && ty != "Bool" && arrayElement(ty) == "") {
        if (recordBody(a, id, ty) == 0) { return; }
    }
    if (kind == "IntLiteral" || kind == "BoolLiteral") {
        let literal = astGet(t, id, "value");
        if (kind == "IntLiteral") { emit(p, id, "int", Int(literal.number)); }
        else { emit(p, id, "bool", Int(literal.number)); }
        return;
    }
    if (kind == "Identifier" || kind == "MemberExpr") {
        transfer(p, id, place(p, id), ty, "read");
        return;
    }
    if (kind == "CallExpr") {
        let callee = childOf(t, id, "callee");
        let fn = a.bindings.getOr(callee, 0);
        let constructor = kindOf(t, fn) == "StructDecl";
        if (fn == 0 || (!constructor && kindOf(t, fn) != "FunctionDecl")) {
            report(a, id, "Expected a direct call or plain record constructor");
            return;
        }
        let count = 0;
        let arity = 0;
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.field == "arguments") {
                expression(p, item.child);
                if (!constructor) {
                    arity += transfer(p, item.child, item.child, a.types.getOr(item.child, ""), "width");
                }
                count++;
            }
        }
        if (constructor) { return; }
        if (count != parameters(t, fn).size()) {
            report(a, id, "Scalar calls require all arguments");
            return;
        }
        emit(p, id, "arity", arity);
        emit(p, id, "call" + resultKind(p, id, ty), fn);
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
        if (kindOf(t, target) == "IndexExpr") {
            let path = arrayPlace(p, target);
            if (op != "=" && code == "") { report(a, id, "Unsupported array update"); return; }
            if (op != "=") { accessArray(p, target, path, false); }
            if (kind == "PostfixExpr") {
                emit(p, id, "write", id);
                emit(p, id, "read", id);
                emit(p, id, "int", 1);
            } else { expression(p, childOf(t, id, "value")); }
            if (op != "=") { emit(p, id, code); }
            accessArray(p, target, path, true);
            if (kind == "PostfixExpr") {
                emit(p, id, "discard");
                emit(p, id, "read", id);
            }
            return;
        }
        let slot = place(p, target);
        if (slot == 0 || (op != "=" && code == "")) { report(a, id, "Unsupported scalar update"); return; }
        // A postfix expression leaves the old value underneath the update.
        if (kind == "PostfixExpr") { emit(p, id, "read", slot); }
        if (op != "=") { emit(p, id, "read", slot); }
        if (kind == "PostfixExpr") { emit(p, id, "int", 1); }
        else { expression(p, childOf(t, id, "value")); }
        if (op != "=") { emit(p, id, code); }
        transfer(p, id, slot, ty, "write");
        if (kind == "AssignExpr") { transfer(p, id, slot, ty, "read"); }
        return;
    }
    report(a, id, "Unsupported scalar expression " + kind);
}

@private func statement(p: Projection, id: Int, loop: Int) -> Void {
    let a = p.model;
    if (a.issues.size() != 0) { return; }
    let t = a.tree;
    let node = astNode(t, id);
    let kind = node.kind;
    if (kind == "Block") {
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            statement(p, item.child, loop);
        }
    } else if (kind == "ReturnStmt") {
        expression(p, childOf(t, id, "value"));
        emit(p, id, "return");
    } else if (kind == "VarDecl" || kind == "ConstDecl") {
        let init = childOf(t, id, "initializer");
        if (init == 0) {
            // Unwritten slots are never observed after definite assignment checking.
            let ty = a.types.getOr(id, "");
            let n = trackedLength(ty);
            let element = arrayElement(ty);
            if (n <= 0 || (element != "Int" && element != "Bool")) {
                report(a, id, "Scalar locals require an initializer"); return;
            }
            for (let i = 0; i < n; i++) {
                if (element == "Bool") { emit(p, id, "bool", 0); }
                else { emit(p, id, "int", 0); }
            }
        } else if (kind == "ConstDecl" && a.types.getOr(id, "") == "Int") {
            let folded = constantInt(t, init, a.bindings, a.types);
            if (folded.ok) { emit(p, id, "int", folded.value); }
            else { expression(p, init); }
        } else { expression(p, init); }
        transfer(p, id, id, a.types.getOr(id, ""), "write");
    } else if (kind == "DeleteArrayStmt") {
        expression(p, childOf(t, id, "target"));
        emit(p, id, "ArrayFree");
        emit(p, id, "discard");
    } else if (kind == "ExprStmt") {
        let expr = childOf(t, id, "expression");
        expression(p, expr);
        transfer(p, expr, expr, a.types.getOr(expr, ""), "discard");
    } else if (kind == "IfStmt") {
        expression(p, childOf(t, id, "condition"));
        emit(p, id, "if");
        statement(p, childOf(t, id, "thenBranch"), loop);
        emit(p, id, "else");
        let other = childOf(t, id, "elseBranch");
        if (other != 0) { statement(p, other, loop); }
        emit(p, id, "end");
    } else if (kind == "WhileStmt" || kind == "ForStmt") {
        if (kind == "ForStmt") { statement(p, childOf(t, id, "init"), loop); }
        emit(p, id, "While", id);
        expression(p, childOf(t, id, "condition"));
        emit(p, id, "body");
        statement(p, childOf(t, id, "body"), id);
        emit(p, id, "step");
        if (kind == "ForStmt") {
            let step = childOf(t, id, "step");
            expression(p, step);
            transfer(p, step, step, a.types.getOr(step, ""), "discard");
        }
        emit(p, id, "back", id);
    } else if (kind == "BreakStmt" || kind == "ContinueStmt") {
        emit(p, id, kind, loop);
    } else { report(a, id, "Unsupported scalar statement " + kind); }
}

func lowerSource(a: Analysis, files: SourceFiles, program: ScalarProgram) -> FlowCheck {
    let streams = makeEventStreams();
    let t = a.tree;
    for (let i = 0; i < a.functions.size() && a.issues.size() == 0; i++) {
        let fn = a.functions.getOr(i, 0);
        let file = files.getOr(fileOf(t, fn) - 1, SourceFile("", "", 0, makeLineStarts(), false));
        let p = Projection(a, file, makeEvents(), makeFieldSlots(), stringBuilder());
        let result = signatureType(a, fn, "result");
        let body = childOf(t, fn, "body");
        if (body == 0) {
            report(a, fn, "Expected a function definition");
            break;
        }
        emit(p, fn, resultKind(p, fn, result), fn);
        let params = parameters(t, fn);
        for (let j = 0; j < params.size(); j++) {
            let param = params.getOr(j, 0);
            transfer(p, param, param, a.types.getOr(param, ""), "param");
        }
        statement(p, body, 0);
        if (!streams.push(p.events)) { report(a, fn, "Cannot allocate scalar function"); }
    }
    if (a.issues.size() != 0) {
        let issue = a.issues.getOr(0, Issue(0, ""));
        return FlowCheck(false, -1, -1, issue.message, 0);
    }
    return lowerEvents(streams, program);
}
