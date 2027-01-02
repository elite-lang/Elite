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
    let element = arrayElement(ty);
    let body = 0;
    let dimension = arrayLength(ty);
    if (element == "") {
        body = recordBody(a, id, ty);
        if (a.issues.size() != 0) { return 0; }
        let node = astNode(a.tree, body);
        dimension = node.count;
    } else if (dimension <= 0 || dimension > 1024) {
        report(a, id, "Expected a fixed array of 1 to 1024 elements");
        return 0;
    }
    if (depth >= 64) {
        report(a, id, "Recursive or unsupported record layout: " + ty);
        return 0;
    }
    let count = 0;
    for (let i = 0; i < dimension && a.issues.size() == 0; i++) {
        let index = i;
        if (op == "write") { index = dimension - 1 - i; }
        let field = -1 - index;
        let childType = element;
        if (body != 0) {
            let item = astAt(a.tree, body, index);
            field = item.child;
            childType = a.types.getOr(field, "");
        }
        let child = 0;
        if (op != "width" && op != "discard" && op != "layout") { child = fieldSlot(p, slot, field); }
        count += transfer(p, id, child, childType, op, depth + 1);
        if (count > 1024) { report(a, id, "Record exceeds 1024 scalar fields"); }
    }
    return count;
}

@private func resultKind(p: Projection, id: Int, ty: String) -> String {
    if (ty == "Int" || ty == "Bool") { return ty; }
    p.layout.clear();
    transfer(p, id, 0, ty, "layout");
    return "Tuple:" + toString(p.layout);
}

// Each runtime index is captured once. The selector is the row-major
// ordinal among the possible destinations, not a copy of the destination.
@private struct Place { let slots: Symbols; let selector: Int; }

@private func guardIndex(p: Projection, arg: Int, bound: Int, op: String) -> Void {
    emit(p, arg, "read", arg);
    emit(p, arg, "int", bound);
    emit(p, arg, op);
    emit(p, arg, "if");
    emit(p, arg, "trap");
    emit(p, arg, "else");
    emit(p, arg, "end");
}

@private func place(p: Projection, id: Int) -> Place {
    let a = p.model;
    let t = a.tree;
    let kind = kindOf(t, id);
    let slots = makeSymbols();
    if (kind == "Identifier") {
        slots.push(a.bindings.getOr(id, 0));
        return Place(slots, 0);
    }
    if (kind == "IndexExpr" || kind == "MemberExpr") {
        let object = childOf(t, id, "object");
        let parent = place(p, object);
        if (a.issues.size() != 0) { return parent; }
        let field = 0;
        if (kind == "MemberExpr") {
            field = a.bindings.getOr(childOf(t, id, "member"), 0);
            if (field == 0) { report(a, id, "Missing record field binding"); return parent; }
        } else {
            let arg = childOf(t, id, "indices");
            let length = arrayLength(a.types.getOr(object, ""));
            let index = 0;
            if (a.stages.values.contains(arg)) { index = a.stages.values.getOr(arg, 0); }
            else if (kindOf(t, arg) == "IntLiteral") {
                let literal = astGet(t, arg, "value");
                index = Int(literal.number);
            } else {
                if (length <= 0 || length * parent.slots.size() > 1024) {
                    report(a, id, "Unsupported indexed layout");
                    return parent;
                }
                expression(p, arg);
                emit(p, arg, "write", arg);
                guardIndex(p, arg, 0, "Less");
                guardIndex(p, arg, length, "GreaterEqual");
                if (parent.selector != 0) {
                    emit(p, id, "read", parent.selector);
                    emit(p, id, "int", length);
                    emit(p, id, "Multiply");
                    emit(p, id, "read", arg);
                    emit(p, id, "Add");
                    emit(p, id, "write", arg);
                }
                for (let i = 0; i < parent.slots.size(); i++) {
                    for (let j = 0; j < length; j++) {
                        slots.push(fieldSlot(p, parent.slots.getOr(i, 0), -1 - j));
                    }
                }
                return Place(slots, arg);
            }
            if (index < 0 || index >= length) { report(a, arg, "Array index out of bounds"); return parent; }
            field = -1 - index;
        }
        for (let i = 0; i < parent.slots.size(); i++) {
            slots.push(fieldSlot(p, parent.slots.getOr(i, 0), field));
        }
        return Place(slots, parent.selector);
    }
    expression(p, id);
    transfer(p, id, id, a.types.getOr(id, ""), "write");
    slots.push(id);
    return Place(slots, 0);
}

// Split the range in half so runtime comparisons and nesting depth are
// logarithmic. Branches consume the same RHS stack or yield the same layout.
@private func accessPlace(p: Projection, id: Int, target: Place, ty: String, op: String, lo: Int = 0, end: Int = 0) -> Void {
    if (p.model.issues.size() != 0) { return; }
    let hi = end;
    if (hi == 0) { hi = target.slots.size(); }
    if (hi - lo <= 1) {
        transfer(p, id, target.slots.getOr(lo, 0), ty, op);
        return;
    }
    let mid = lo + (hi - lo) / 2;
    emit(p, id, "read", target.selector);
    emit(p, id, "int", mid);
    emit(p, id, "Less");
    emit(p, id, "if");
    accessPlace(p, id, target, ty, op, lo, mid);
    emit(p, id, "else");
    accessPlace(p, id, target, ty, op, mid, hi);
    emit(p, id, "end");
}

// Emit leaves in constructor order. Count expanded leaves, including shared
// subrecords, before they can amplify into an unbounded event stream.
@private func emitStaged(p: Projection, id: Int, ty: String, value: Int, remaining: Int, depth: Int) -> Int {
    let a = p.model;
    if (remaining <= 0 || depth > 64) {
        report(a, id, "Compile-time record exceeds layout limits");
        return 0;
    }
    if (ty == "Int" || ty == "Bool") {
        if (ty == "Bool") { emit(p, id, "bool", value); }
        else { emit(p, id, "int", value); }
        return remaining - 1;
    }
    let record = a.stages.records.getOr(value - 1, StageRecord(0, makeNodeRefs()));
    let layout = astNode(a.tree, record.body);
    let element = arrayElement(ty);
    if (element != "") {
        if (layout.kind != "ListNode" || layout.count != arrayLength(ty) || layout.count == 0) {
            report(a, id, "Mismatched compile-time array layout");
            return 0;
        }
    } else if (record.body != recordBody(a, id, ty)) {
        report(a, id, "Mismatched compile-time record layout");
        return 0;
    }
    let left = remaining;
    for (let i = 0; i < layout.count && a.issues.size() == 0; i++) {
        let field = -1 - i;
        let childType = element;
        if (element == "") {
            let slot = astAt(a.tree, record.body, i);
            field = slot.child;
            childType = a.types.getOr(field, "");
        }
        if (!record.fields.contains(field)) { report(a, id, "Missing compile-time field"); return 0; }
        left = emitStaged(p, id, childType, record.fields.getOr(field, 0), left, depth + 1);
    }
    return left;
}

// The use-site node is also the generated function's binding. Different
// evaluations of the same lambda can have distinct capture values.
@private func closureSite(a: Analysis, id: Int) -> Int {
    let site = id;
    if (kindOf(a.tree, id) == "Identifier") {
        let decl = a.bindings.getOr(id, 0);
        if (kindOf(a.tree, decl) != "VarDecl" && kindOf(a.tree, decl) != "ConstDecl") { return 0; }
        site = childOf(a.tree, decl, "initializer");
    }
    if (!a.stages.values.contains(site) || fnParts(a.types.getOr(site, "")).size() == 0) { return 0; }
    return site;
}

@private func expression(p: Projection, id: Int) -> Void {
    let a = p.model;
    if (a.issues.size() != 0) { return; }
    let t = a.tree;
    let node = astNode(t, id);
    let kind = node.kind;
    let ty = a.types.getOr(id, "");
    if (ty != "Int" && ty != "Bool" && arrayElement(ty) == "") {
        if (recordBody(a, id, ty) == 0) { return; }
    }
    if (a.stages.values.contains(id)) {
        emitStaged(p, id, ty, a.stages.values.getOr(id, 0), 1024, 0);
        return;
    }
    if (kind == "IntLiteral" || kind == "BoolLiteral") {
        let literal = astGet(t, id, "value");
        if (kind == "IntLiteral") { emit(p, id, "int", Int(literal.number)); }
        else { emit(p, id, "bool", Int(literal.number)); }
        return;
    }
    if (kind == "ListNode") {
        if (node.count == 0 || node.count > 1024) { report(a, id, "Unsupported array size"); return; }
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            expression(p, item.child);
        }
        return;
    }
    if (kind == "Identifier" || kind == "MemberExpr" || kind == "IndexExpr") {
        accessPlace(p, id, place(p, id), ty, "read");
        return;
    }
    if (kind == "CallExpr") {
        let callee = childOf(t, id, "callee");
        let fn = a.bindings.getOr(callee, 0);
        let generated = closureSite(a, callee);
        if (generated != 0) { fn = generated; }
        if (fn == 0 && textOf(t, callee, "name") == "len") {
            let arg = childOf(t, id, "arguments");
            let array = a.types.getOr(arg, "");
            if (arrayElement(array) != "") {
                expression(p, arg);
                transfer(p, arg, 0, array, "discard");
                emit(p, id, "int", arrayLength(array));
                return;
            }
        }
        let constructor = kindOf(t, fn) == "StructDecl";
        if (fn == 0 || (!constructor && generated == 0 && kindOf(t, fn) != "FunctionDecl")) {
            report(a, id, "Expected a direct call or plain record constructor");
            return;
        }
        let count = 0;
        let arity = 0;
        // Keep argument effects in source order, then reload named fields
        // in layout order. Positional arguments already form the prefix.
        let named = 0;
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.field == "arguments") {
                if (constructor && kindOf(t, item.child) == "NamedArg") {
                    let arg = childOf(t, item.child, "value");
                    let field = a.bindings.getOr(item.child, 0);
                    expression(p, arg);
                    transfer(p, arg, fieldSlot(p, id, field), a.types.getOr(field, ""), "write");
                    named++;
                } else { expression(p, item.child); }
                if (!constructor) {
                    arity += transfer(p, item.child, item.child, a.types.getOr(item.child, ""), "width");
                }
                count++;
            }
        }
        if (constructor) {
            let body = childOf(t, fn, "body");
            for (let i = count - named; i < count; i++) {
                let slot = astAt(t, body, i);
                transfer(p, id, fieldSlot(p, id, slot.child), a.types.getOr(slot.child, ""), "read");
            }
            return;
        }
        if (generated == 0 && count != parameters(t, fn).size()) {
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
        let slot = place(p, target);
        if (op != "=" && code == "") { report(a, id, "Unsupported scalar update"); return; }
        // A postfix expression leaves the old value underneath the update.
        if (kind == "PostfixExpr") { accessPlace(p, id, slot, ty, "read"); }
        if (op != "=") { accessPlace(p, id, slot, ty, "read"); }
        if (kind == "PostfixExpr") { emit(p, id, "int", 1); }
        else { expression(p, childOf(t, id, "value")); }
        if (op != "=") { emit(p, id, code); }
        accessPlace(p, id, slot, ty, "write");
        if (kind == "AssignExpr") { accessPlace(p, id, slot, ty, "read"); }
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
        if (init == 0) { report(a, id, "Scalar locals require an initializer"); return; }
        if (closureSite(a, init) != 0) { return; }
        expression(p, init);
        transfer(p, id, id, a.types.getOr(id, ""), "write");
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

@private func closureBody(p: Projection, site: Int) -> Void {
    let a = p.model;
    let t = a.tree;
    let index = a.stages.values.getOr(site, 0);
    let closure = a.stages.records.getOr(index - 1, StageRecord(0, makeNodeRefs()));
    let body = childOf(t, closure.body, "body");
    emit(p, site, resultKind(p, site, a.types.getOr(body, "")), site);
    let params = parameters(t, closure.body);
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        transfer(p, param, param, a.types.getOr(param, ""), "param");
    }
    // Materialize only free variables actually referenced by the lambda.
    let seen = makeAssigned();
    let stack = makeSymbols();
    stack.push(body);
    while (stack.size() > 0 && a.issues.size() == 0) {
        let last = stack.size() - 1;
        let id = stack.getOr(last, 0);
        stack.removeAt(last);
        let node = astNode(t, id);
        if (node.kind == "Identifier") {
            let key = a.bindings.getOr(id, 0);
            if (closure.fields.contains(key) && seen.add(key)) {
                let ty = a.types.getOr(id, "");
                emitStaged(p, site, ty, closure.fields.getOr(key, 0), 1024, 0);
                transfer(p, site, key, ty, "write");
            }
        }
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.tag == "Child") { stack.push(item.child); }
        }
    }
    expression(p, body);
    emit(p, body, "return");
}

func lowerSource(a: Analysis, files: SourceFiles, program: ScalarProgram) -> FlowCheck {
    let streams = makeEventStreams();
    let t = a.tree;
    for (let i = 0; i < a.functions.size() && a.issues.size() == 0; i++) {
        let fn = a.functions.getOr(i, 0);
        // Direct compile-time calls have already been replaced by scalar values.
        if (hasModifier(t, fn, "comptime")) { continue; }
        let file = files.getOr(fileOf(t, fn) - 1, SourceFile("", "", 0, makeLineStarts(), false));
        let p = Projection(a, file, makeEvents(), makeFieldSlots(), stringBuilder());
        let result = annotation(t, fn, "result");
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
    for (let i = 0; i < a.stages.closures.size() && a.issues.size() == 0; i++) {
        let site = a.stages.closures.getOr(i, 0);
        let file = files.getOr(fileOf(t, site) - 1, SourceFile("", "", 0, makeLineStarts(), false));
        let p = Projection(a, file, makeEvents(), makeFieldSlots(), stringBuilder());
        closureBody(p, site);
        if (!streams.push(p.events)) { report(a, site, "Cannot allocate generated function"); }
    }
    if (a.issues.size() != 0) {
        let issue = a.issues.getOr(0, Issue(0, ""));
        return FlowCheck(false, -1, -1, issue.message, 0);
    }
    return lowerEvents(streams, program);
}
