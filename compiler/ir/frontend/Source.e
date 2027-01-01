import compiler.sema.Shapes;
import compiler.ast.Tree;
import compiler.sema.Model;
import compiler.source;
import compiler.ir.lowering;
import compiler.analysis;
import compiler.ir.flow;
import std.strings;

specialize FieldSlots = std.Map(String, Int);

// Source bindings and overload targets use B6 declaration IDs. Field slots are local to one function.
struct Projection {
    let model: Analysis;
    let file: SourceFile;
    let events: Events;
    let actions: Symbols;
    let fields: FieldSlots;
    let memory: FieldSlots;
    let layout: StringBuilder;
    let literals: SlotTypes;
    let ids: FieldSlots;
    let result: String;
}

@private func emit(p: Projection, id: Int, op: String, arg: Int = 0, high: Int = 0) -> Void {
    let node = astNode(p.model.tree, id);
    let pos = locate(p.file, node.span.begin);
    if (!p.events.push(Event(op, arg, high, FlowLocation(pos.line, pos.column)))) {
        report(p.model, id, "Cannot allocate scalar event");
    }
}

@private func operation(op: String) -> String {
    if (op == "+" || op == "+=" || op == "++") { return "Add"; }
    if (op == "-" || op == "-=" || op == "--") { return "Subtract"; }
    if (op == "*" || op == "*=") { return "Multiply"; }
    if (op == "/" || op == "/=") { return "Divide"; }
    if (op == "%" || op == "%=") { return "Remainder"; }
    if (op == "&" || op == "&=") { return "BitAnd"; }
    if (op == "|" || op == "|=") { return "BitOr"; }
    if (op == "^" || op == "^=") { return "BitXor"; }
    if (op == "<<" || op == "<<=") { return "ShiftLeft"; }
    if (op == ">>" || op == ">>=") { return "ShiftRight"; }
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
        report(a, id, "Expected Int, Int64, Bool, String or nonempty plain record, got " + ty);
    }
    return found;
}

// Memory is private to the bootstrap program. A layout describes the
// consecutive four-byte cells of a record in declaration order.
@private func layout(a: Analysis, id: Int, ty: String, depth: Int = 0) -> String {
    if (ty == "Int") { return "I"; }
    if (ty == "Bool") { return "B"; }
    if (depth >= 64 || depth >= a.records.size() || pointerBase(ty) != "") {
        report(a, id, "Unsupported addressable type " + ty);
        return "";
    }
    let body = recordBody(a, id, ty);
    let result = "";
    for (let i = 0; i < astNode(a.tree, body).count && a.issues.size() == 0; i++) {
        let field = astAt(a.tree, body, i).child;
        result = result + layout(a, id, a.types.getOr(field, ""), depth + 1);
        if (len(result) > 1024) { report(a, id, "Record exceeds 1024 scalar fields"); }
    }
    return result;
}

@private func markAddresses(p: Projection, id: Int) -> Void {
    let a = p.model;
    let t = a.tree;
    if (kindOf(t, id) == "UnaryExpr" && textOf(t, id, "op") == "&") {
        let base = childOf(t, id, "operand");
        while (kindOf(t, base) == "MemberExpr") { base = childOf(t, base, "object"); }
        if (pointerBase(a.types.getOr(base, "")) == "") {
            let decl = a.bindings.getOr(base, 0);
            if (kindOf(t, decl) != "VarDecl" && kindOf(t, decl) != "ConstDecl") {
                report(a, id, "Expected addressable local");
                return;
            }
            p.memory.put(toString(decl), 1);
        }
    }
    for (let i = 0; i < astNode(t, id).count; i++) {
        let child = astAt(t, id, i).child;
        if (child > 0) { markAddresses(p, child); }
    }
}

@private func memoryTransfer(p: Projection, id: Int, slot: Int, ty: String, op: String) -> Int {
    let shape = layout(p.model, id, ty);
    for (let i = 0; i < len(shape); i++) {
        let index = i;
        if (op == "write") { index = len(shape) - 1 - i; }
        emit(p, id, "read", slot);
        if (len(shape) > 1) { emit(p, id, "field*" + shape[index:index + 1], index); }
        if (op == "read") { emit(p, id, "Load"); }
        else { emit(p, id, "Store"); }
    }
    return len(shape);
}

// Constructors leave all leaves on the stack in declaration order. Store
// in reverse order so that the entire RHS is evaluated before any mutation.
@private func transfer(p: Projection, id: Int, slot: Int, ty: String, op: String, depth: Int = 0) -> Int {
    let a = p.model;
    if (a.issues.size() != 0) { return 0; }
    if ((op == "read" || op == "write") && p.memory.contains(toString(slot))) {
        return memoryTransfer(p, id, slot, ty, op);
    }
    if (pointerBase(ty) != "") {
        if (depth != 0) { report(a, id, "Pointer fields cannot escape into records"); return 0; }
        if (op == "param") { emit(p, id, "param*" + layout(a, id, pointerBase(ty)), slot); }
        else if (op != "width") { emit(p, id, op, slot); }
        return 1;
    }
    if (flowValueType(ty)) {
        if (depth > 0 && ty != "Int" && ty != "Bool" && ty != "String" && ty != "Int64") { report(a, id, "Unsupported function field"); return 0; }
        if (op == "param") { emit(p, id, "param" + ty, slot); }
        else if (op == "layout") {
            let tag = "I";
            if (ty == "Int64") { tag = "L"; }
            if (ty == "Bool") { tag = "B"; }
            if (ty == "String") { tag = "S"; }
            if (!p.layout.append(tag)) { report(a, id, "Cannot allocate result layout"); }
        }
        else if (op != "width") { emit(p, id, op, slot); }
        return 1;
    }
    if (stringCount(ty) > 0 && (op == "read" || op == "write" || op == "discard")) {
        emit(p, id, op, slot);
        return 1;
    }
    let body = recordBody(a, id, ty);
    if (a.issues.size() != 0) { return 0; }
    if (depth >= a.records.size() || depth >= 64) {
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
    if (flowValueType(ty)) { return ty; }
    p.layout.clear();
    transfer(p, id, 0, ty, "layout");
    return "Tuple:" + toString(p.layout);
}

@private func place(p: Projection, id: Int) -> Int {
    let a = p.model;
    let t = a.tree;
    let kind = kindOf(t, id);
    if (kind == "Identifier") { return a.bindings.getOr(id, 0); }
    if (kind == "UnaryExpr" && textOf(t, id, "op") == "*") {
        expression(p, childOf(t, id, "operand"));
        emit(p, id, "write", id);
        p.memory.put(toString(id), 1);
        return id;
    }
    if (kind == "MemberExpr") {
        let object = childOf(t, id, "object");
        let owner = a.types.getOr(object, "");
        let parent = 0;
        if (pointerBase(owner) != "") { expression(p, object); owner = pointerBase(owner); }
        else { parent = place(p, object); }
        let field = a.bindings.getOr(childOf(t, id, "member"), 0);
        if (field == 0) { report(a, id, "Missing record field binding"); return 0; }
        if (parent == 0 || p.memory.contains(toString(parent))) {
            if (parent != 0) { emit(p, id, "read", parent); }
            let body = recordBody(a, id, owner);
            let offset = 0;
            for (let i = 0; i < astNode(t, body).count; i++) {
                let item = astAt(t, body, i).child;
                if (item == field) { break; }
                offset += len(layout(a, id, a.types.getOr(item, "")));
            }
            emit(p, id, "field*" + layout(a, id, a.types.getOr(field, "")), offset);
            emit(p, id, "write", id);
            p.memory.put(toString(id), 1);
            return id;
        }
        return fieldSlot(p, parent, field);
    }
    // Projecting a temporary must still evaluate all its arguments once.
    expression(p, id);
    transfer(p, id, id, a.types.getOr(id, ""), "write");
    return id;
}

@private func argument(p: Projection, id: Int, expected: String) -> Void {
    expression(p, id);
    if (expected == "Int64" && p.model.types.getOr(id, "") == "Int") { emit(p, id, "Extend"); }
}

@private func expression(p: Projection, id: Int) -> Void {
    let a = p.model;
    if (a.issues.size() != 0) { return; }
    let t = a.tree;
    let node = astNode(t, id);
    let kind = node.kind;
    let ty = a.types.getOr(id, "");
    if (kind == "UnaryExpr" && textOf(t, id, "op") == "&") {
        let slot = place(p, childOf(t, id, "operand"));
        if (!p.memory.contains(toString(slot))) { report(a, id, "Expected addressable local"); return; }
        emit(p, id, "read", slot);
        return;
    }
    if (kind == "UnaryExpr" && textOf(t, id, "op") == "*") {
        transfer(p, id, place(p, id), ty, "read");
        return;
    }
    if (kind == "BinaryExpr" && pointerBase(ty) != "") {
        let lhs = childOf(t, id, "left");
        expression(p, lhs);
        expression(p, childOf(t, id, "right"));
        if (textOf(t, id, "op") == "-") { emit(p, id, "Retreat"); }
        else if (a.types.getOr(lhs, "") == "Int") { emit(p, id, "OffsetFirst"); }
        else { emit(p, id, "Advance"); }
        return;
    }
    if (!flowValueType(ty) && stringCount(ty) == 0 && pointerBase(ty) == "") {
        if (recordBody(a, id, ty) == 0) { return; }
    }
    if (kind == "ListNode" && stringCount(ty) == node.count) {
        for (let i = 0; i < node.count; i++) { expression(p, astAt(t, id, i).child); }
        emit(p, id, "Strings", node.count);
        return;
    }
    if (kind == "IndexExpr" && ty == "String") {
        expression(p, childOf(t, id, "object"));
        expression(p, childOf(t, id, "indices"));
        emit(p, id, "Index");
        return;
    }
    if (kind == "StringLiteral") {
        let text = textOf(t, id, "value");
        let index = p.ids.getOr(text, -1);
        if (index < 0) {
            index = p.literals.size();
            if (!p.literals.push(text)) { report(a, id, "Cannot allocate string literal"); return; }
            p.ids.put(text, index);
        }
        emit(p, id, "string", index);
        return;
    }
    if (kind == "SliceExpr") {
        expression(p, childOf(t, id, "object"));
        let lo = childOf(t, id, "lower");
        let hi = childOf(t, id, "upper");
        if (lo == 0) { emit(p, id, "int", 0); } else { expression(p, lo); }
        if (hi == 0) { emit(p, id, "Slice", 2); }
        else { expression(p, hi); emit(p, id, "Slice", 3); }
        return;
    }
    if (kind == "IntLiteral" || kind == "BoolLiteral") {
        let literal = astGet(t, id, "value");
        if (ty == "Int64") {
            emit(p, id, "int64", Int(literal.number), Int(literal.number / 4294967296));
        } else if (kind == "IntLiteral") { emit(p, id, "int", Int(literal.number)); }
        else { emit(p, id, "bool", Int(literal.number)); }
        return;
    }
    let binding = a.bindings.getOr(id, 0);
    if (kind == "Identifier" && binding != 0) {
        if (kindOf(t, binding) == "FunctionDecl") {
            emit(p, id, "arity");
            emit(p, id, "closure" + ty, binding);
        } else { transfer(p, id, binding, ty, "read"); }
        return;
    }
    if (kind == "LambdaExpr") {
        let slots = a.captures.getOr(id, makeSymbols());
        for (let i = 0; i < slots.size(); i++) {
            let captured = slots.getOr(i, 0);
            transfer(p, id, captured, a.types.getOr(captured, ""), "read");
        }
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
    if (kind == "MemberExpr") {
        transfer(p, id, place(p, id), ty, "read");
        return;
    }
    if (kind == "CallExpr") {
        let callee = childOf(t, id, "callee");
        let fn = a.bindings.getOr(callee, 0);
        if (fn == 0 && textOf(t, callee, "name") == "Int64") {
            let arg = childOf(t, id, "arguments");
            expression(p, arg);
            if (a.types.getOr(arg, "") != "Int64") { emit(p, id, "Extend"); }
            return;
        }
        if (fn == 0 && textOf(t, callee, "name") == "len") {
            let arg = childOf(t, id, "arguments");
            if (stringCount(a.types.getOr(arg, "")) > 0) {
                expression(p, arg);
                emit(p, id, "Count");
                return;
            }
            if (a.types.getOr(arg, "") == "String") {
                expression(p, arg);
                emit(p, id, "Length");
                return;
            }
        }
        if (textOf(t, callee, "name") == "Int") {
            for (let i = 0; i < node.count; i++) {
                let item = astAt(t, id, i);
                if (item.field != "arguments") { continue; }
                let diff = item.child;
                let left = childOf(t, diff, "left");
                if (kindOf(t, diff) == "BinaryExpr" && textOf(t, diff, "op") == "-" &&
                    pointerBase(a.types.getOr(left, "")) != "") {
                    expression(p, left);
                    expression(p, childOf(t, diff, "right"));
                    emit(p, id, "Distance");
                    return;
                }
            }
        }
        let constructor = kindOf(t, fn) == "StructDecl";
        let direct = fn != 0 && kindOf(t, fn) == "FunctionDecl";
        if (!direct && !constructor) { expression(p, callee); }
        let count = 0;
        let arity = 0;
        let params = parameters(t, fn);
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.field == "arguments") {
                let formal = params.getOr(count, 0);
                if (constructor) { formal = astAt(t, childOf(t, fn, "body"), count).child; }
                argument(p, item.child, a.types.getOr(formal, ""));
                if (!constructor) {
                    arity += transfer(p, item.child, item.child, a.types.getOr(item.child, ""), "width");
                }
                count++;
            }
        }
        if (constructor) { return; }
        if (direct && count != params.size()) {
            report(a, id, "Scalar calls require all arguments");
            return;
        }
        emit(p, id, "arity", arity);
        if (direct) { emit(p, id, "call" + resultKind(p, id, ty), fn); }
        else { emit(p, id, "indirect" + ty); }
        return;
    }
    let op = textOf(t, id, "op");
    let code = operation(op);
    if (ty == "String" && code == "Add") { code = "Concat"; }
    if (kind == "UnaryExpr" && (op == "!" || op == "-" || op == "+" || op == "~")) {
        if (ty == "Int64" && op == "-") {
            emit(p, id, "int64", 0);
            expression(p, childOf(t, id, "operand"));
            emit(p, id, "Subtract");
            return;
        }
        expression(p, childOf(t, id, "operand"));
        if (op == "-") { emit(p, id, "Negate"); }
        if (op == "!") { emit(p, id, "Not"); }
        if (op == "~") { emit(p, id, "Complement"); }
        return;
    }
    if (kind == "BinaryExpr") {
        let left = childOf(t, id, "left");
        let rhs = childOf(t, id, "right");
        let wide = a.types.getOr(left, "") == "Int64" || a.types.getOr(rhs, "") == "Int64";
        let expected = "";
        if (wide) { expected = "Int64"; }
        argument(p, left, expected);
        if (op == "&&" || op == "||") {
            emit(p, id, "if");
            if (op == "&&") { expression(p, rhs); } else { emit(p, id, "bool", 1); }
            emit(p, id, "else");
            if (op == "||") { expression(p, rhs); } else { emit(p, id, "bool", 0); }
            emit(p, id, "end");
            return;
        }
        if (code == "") { report(a, id, "Unsupported scalar operator " + op); return; }
        argument(p, rhs, expected);
        emit(p, id, code);
        return;
    }
    if (kind == "AssignExpr" || kind == "PostfixExpr") {
        let target = childOf(t, id, "target");
        if (kind == "PostfixExpr") { target = childOf(t, id, "operand"); }
        if (kindOf(t, target) == "IndexExpr") { report(a, id, "Unsupported array element update"); return; }
        let slot = place(p, target);
        if (slot == 0 || (op != "=" && code == "")) { report(a, id, "Unsupported scalar update"); return; }
        // A postfix expression leaves the old value underneath the update.
        if (kind == "PostfixExpr") { transfer(p, id, slot, ty, "read"); }
        if (op != "=") { transfer(p, id, slot, ty, "read"); }
        if (kind == "PostfixExpr") { emit(p, id, "int", 1); if (ty == "Int64") { emit(p, id, "Extend"); } }
        else { argument(p, childOf(t, id, "value"), ty); }
        if (op != "=") { emit(p, id, code); }
        transfer(p, id, slot, ty, "write");
        if (kind == "AssignExpr") { transfer(p, id, slot, ty, "read"); }
        return;
    }
    report(a, id, "Unsupported scalar expression " + kind);
}

@private func cleanups(p: Projection, base: Int) -> Void {
    for (let i = p.actions.size(); i > base; i--) {
        let action = p.actions.getOr(i - 1, 0);
        expression(p, action);
        transfer(p, action, action, p.model.types.getOr(action, ""), "discard");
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
        argument(p, childOf(t, id, "value"), p.result);
        cleanups(p, 0);
        emit(p, id, "return");
    } else if (kind == "VarDecl" || kind == "ConstDecl") {
        let init = childOf(t, id, "initializer");
        if (init == 0) { report(a, id, "Scalar locals require an initializer"); return; }
        if (p.memory.contains(toString(id))) {
            emit(p, id, "alloc*" + layout(a, id, a.types.getOr(id, "")));
            emit(p, id, "write", id);
        }
        argument(p, init, a.types.getOr(id, ""));
        transfer(p, id, id, a.types.getOr(id, ""), "write");
    } else if (kind == "ExprStmt") {
        let expr = childOf(t, id, "expression");
        expression(p, expr);
        transfer(p, expr, expr, a.types.getOr(expr, ""), "discard");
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
            let step = childOf(t, id, "step");
            expression(p, step);
            transfer(p, step, step, a.types.getOr(step, ""), "discard");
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
    let ids = makeFieldSlots();
    let t = a.tree;
    let named = a.functions.size();
    for (let i = 0; i < named + a.captures.size() && a.issues.size() == 0; i++) {
        let fn = sourceFunction(a, i);
        let file = files.getOr(fileOf(t, fn) - 1, SourceFile("", "", 0, makeLineStarts(), false));
        let result = annotation(t, fn, "result");
        let p = Projection(a, file, makeEvents(), makeSymbols(), makeFieldSlots(), makeFieldSlots(), stringBuilder(), program.literals, ids, result);
        let body = childOf(t, fn, "body");
        if (i >= named) {
            let parts = fnParts(a.types.getOr(fn, ""));
            result = parts.getOr(parts.size() - 1, "");
        }
        if (pointerBase(result) != "") {
            report(a, fn, "Pointer results may escape local storage");
            break;
        }
        if (body == 0) {
            report(a, fn, "Expected a scalar function definition");
            break;
        }
        emit(p, fn, resultKind(p, fn, result), fn);
        let slots = a.captures.getOr(fn, makeSymbols());
        for (let j = 0; j < slots.size(); j++) {
            let slot = slots.getOr(j, 0);
            let ty = a.types.getOr(slot, "");
            if (!flowValueType(ty)) { report(a, fn, "Unsupported capture type: " + ty); break; }
            emit(p, fn, "param" + ty, slot);
        }
        let params = parameters(t, fn);
        for (let j = 0; j < params.size(); j++) {
            let param = params.getOr(j, 0);
            transfer(p, param, param, a.types.getOr(param, ""), "param");
        }
        markAddresses(p, body);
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
