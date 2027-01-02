import compiler.sema.Shapes;
import compiler.ast.Tree;
import compiler.sema.Model;
import compiler.source;
import compiler.ir.lowering;
import compiler.analysis;
import std.strings;

specialize FieldSlots = std.Map(String, Int);

// Source bindings and overload targets use B6 declaration IDs. Field slots are local to one function.
struct Cleanup { let slot: Int; let ty: String; let loop: Int; }
specialize Cleanups = std.Vector(Cleanup);
struct Projection {
    let cleanups: Cleanups;
    let handles: IRHandles;
    let model: Analysis;
    let file: SourceFile;
    let events: Events;
    let fields: FieldSlots;
    let layout: StringBuilder;
    // -1 outside an inline body, zero for an inlined Void function.
    let inlineWidth: Int;
    let original: Int;
    let generated: Int;
    let patch: Symbols;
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
    slot = p.model.tree.nodes.size() + p.handles.size() + 1 + p.fields.size();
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
    if (op == "drop") {
        if (!managed(a, ty)) { return 0; }
        let hook = a.stages.drops.getOr(ty, 0);
        if (hook != 0) {
            let width = transfer(p, id, slot, ty, "read");
            emit(p, id, "arity", width);
            emit(p, id, "callVoid", hook);
        }
        // The outer destructor sees intact fields. Then descend in reverse
        // layout order, using the same slots as construction and assignment.
    }
    if (ty == "Void" && (op == "discard" || op == "width")) { return 0; }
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
        if (op == "write" || op == "drop") { index = dimension - 1 - i; }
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
    if (ty == "Void" || ty == "Int" || ty == "Bool") { return ty; }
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
    let handle = a.stages.ir.nodes.getOr(site, emptyHandle());
    if (handle.op == "function") { return handle.target; }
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
    for (let i = 0; i < p.patch.size(); i += 2) {
        if (p.patch.getOr(i, 0) != id) { continue; }
        let literal = astGet(t, p.patch.getOr(i + 1, 0), "value");
        emitStaged(p, id, ty, Int(literal.number), 1024, 0);
        return;
    }
    if (ty != "Int" && ty != "Bool" && !(ty == "Void" && kind == "CallExpr") && arrayElement(ty) == "") {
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
        if (managed(a, ty)) { report(a, id, "Copy of managed value requires onBindingCopied"); return; }
        accessPlace(p, id, place(p, id), ty, "read");
        return;
    }
    if (kind == "CallExpr") {
        let callee = childOf(t, id, "callee");
        let fn = a.bindings.getOr(callee, 0);
        let generated = closureSite(a, callee);
        if (generated != 0) { fn = generated; }
        if (p.original != 0 && fn == p.original) { fn = p.generated; generated = fn; }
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
        if (managed(a, ty)) { report(a, id, "Managed reassignment requires ownership lowering"); return; }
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

@private func own(p: Projection, slot: Int, ty: String, loop: Int) -> Void {
    if (managed(p.model, ty)) { p.cleanups.push(Cleanup(slot, ty, loop)); }
}

@private func destroy(p: Projection, id: Int, slot: Int, ty: String) -> Void {
    transfer(p, id, slot, ty, "drop");
}

@private func discardResult(p: Projection, id: Int, ty: String) -> Void {
    if (managed(p.model, ty)) {
        let temp = fieldSlot(p, id, 0);
        transfer(p, id, temp, ty, "write");
        destroy(p, id, temp, ty);
    } else { transfer(p, id, 0, ty, "discard"); }
}

// Emit a snapshot on each outgoing edge. Other branches still own their
// bindings. A deferred expression reads the bindings at the point of exit.
@private func unwind(p: Projection, start: Int, loop: Int, moved: Int) -> Void {
    for (let i = p.cleanups.size() - 1; i >= start; i--) {
        let item = p.cleanups.getOr(i, Cleanup(0, "", 0));
        if (loop != 0 && item.loop != loop) { break; }
        if (item.ty == "") { expression(p, item.slot); }
        else if (item.slot != moved) { destroy(p, item.slot, item.slot, item.ty); }
    }
}

@private func closeScope(p: Projection, id: Int, base: Int) -> Void {
    if (p.cleanups.size() == base) { return; }
    emit(p, id, "fallthrough");
    unwind(p, base, 0, 0);
    emit(p, id, "finish");
    while (p.cleanups.size() > base) { p.cleanups.removeAt(p.cleanups.size() - 1); }
}

@private func functionBody(p: Projection, fn: Int, result: String) -> Void {
    let t = p.model.tree;
    let body = childOf(t, fn, "body");
    let params = parameters(t, fn);
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        let ty = p.model.types.getOr(param, "");
        // A destructor borrows its argument.
        if (p.model.stages.drops.getOr(ty, 0) != fn) { own(p, param, ty, 0); }
    }
    statement(p, body, 0);
    closeScope(p, body, 0);
    if (result == "Void") {
        emit(p, body, "fallthrough");
        if (p.inlineWidth == 0) { emit(p, body, "inlineReturn"); }
        else { emit(p, body, "return"); }
        emit(p, body, "finish");
    }
}

@private func scopedStatement(p: Projection, id: Int, loop: Int) -> Void {
    let base = p.cleanups.size();
    statement(p, id, loop);
    closeScope(p, id, base);
}

@private func statement(p: Projection, id: Int, loop: Int) -> Void {
    let a = p.model;
    if (a.issues.size() != 0) { return; }
    let t = a.tree;
    let node = astNode(t, id);
    let kind = node.kind;
    if (kind == "Block") {
        let base = p.cleanups.size();
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            statement(p, item.child, loop);
        }
        closeScope(p, id, base);
    } else if (kind == "DeferStmt") {
        let action = childOf(t, id, "action");
        p.cleanups.push(Cleanup(childOf(t, action, "expression"), "", loop));
    } else if (kind == "ReturnStmt") {
        let value = childOf(t, id, "value");
        let moved = 0;
        if (value != 0) {
            let ty = a.types.getOr(value, "");
            let binding = a.bindings.getOr(value, 0);
            if (managed(a, ty) && kindOf(t, value) == "Identifier" &&
                (kindOf(t, binding) == "VarDecl" || kindOf(t, binding) == "ConstDecl")) {
                moved = binding;
                transfer(p, value, binding, ty, "read");
            } else { expression(p, value); }
        }
        unwind(p, 0, 0, moved);
        if (p.inlineWidth >= 0) { emit(p, id, "inlineReturn", p.inlineWidth); }
        else { emit(p, id, "return"); }
    } else if (kind == "VarDecl" || kind == "ConstDecl") {
        let init = childOf(t, id, "initializer");
        if (init == 0) { report(a, id, "Scalar locals require an initializer"); return; }
        if (closureSite(a, init) != 0 || a.types.getOr(id, "") == "IRNode" ||
            a.types.getOr(id, "") == "FunctionBuilder") { return; }
        expression(p, init);
        transfer(p, id, id, a.types.getOr(id, ""), "write");
        own(p, id, a.types.getOr(id, ""), loop);
    } else if (kind == "ExprStmt") {
        let expr = childOf(t, id, "expression");
        if (a.stages.ir.nodes.contains(expr) && a.types.getOr(expr, "") == "IRNode") { return; }
        expression(p, expr);
        if (kindOf(t, expr) == "CallExpr") { discardResult(p, expr, a.types.getOr(expr, "")); }
        else { transfer(p, expr, expr, a.types.getOr(expr, ""), "discard"); }
    } else if (kind == "IfStmt") {
        expression(p, childOf(t, id, "condition"));
        emit(p, id, "if");
        scopedStatement(p, childOf(t, id, "thenBranch"), loop);
        emit(p, id, "else");
        let other = childOf(t, id, "elseBranch");
        if (other != 0) { scopedStatement(p, other, loop); }
        emit(p, id, "end");
    } else if (kind == "WhileStmt" || kind == "ForStmt") {
        let base = p.cleanups.size();
        if (kind == "ForStmt") { statement(p, childOf(t, id, "init"), loop); }
        emit(p, id, "While", id);
        expression(p, childOf(t, id, "condition"));
        emit(p, id, "body");
        scopedStatement(p, childOf(t, id, "body"), id);
        emit(p, id, "step");
        if (kind == "ForStmt") {
            let step = childOf(t, id, "step");
            expression(p, step);
            transfer(p, step, step, a.types.getOr(step, ""), "discard");
        }
        emit(p, id, "back", id);
        closeScope(p, id, base);
    } else if (kind == "BreakStmt" || kind == "ContinueStmt") {
        unwind(p, 0, loop, 0);
        emit(p, id, kind, loop);
    } else { report(a, id, "Unsupported scalar statement " + kind); }
}

@private func closureBody(p: Projection, site: Int) -> Void {
    let a = p.model;
    let t = a.tree;
    let index = a.stages.values.getOr(site, 0);
    let closure = a.stages.records.getOr(index - 1, StageRecord(0, makeNodeRefs()));
    let body = childOf(t, closure.body, "body");
    if (p.inlineWidth < 0) { emit(p, site, resultKind(p, site, a.types.getOr(body, "")), site); }
    let params = parameters(t, closure.body);
    for (let i = 0; i < params.size(); i++) {
        let j = i;
        let op = "param";
        if (p.inlineWidth >= 0) { j = params.size() - 1 - i; op = "write"; }
        let param = params.getOr(j, 0);
        transfer(p, param, param, a.types.getOr(param, ""), op);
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
    if (p.inlineWidth >= 0) { emit(p, body, "inlineReturn", p.inlineWidth); }
    else { emit(p, body, "return"); }
}

@private func builtSlot(p: Projection, id: Int) -> Int {
    let item = p.handles.getOr(id, emptyHandle());
    if (item.op != "getField") { return id; }
    return fieldSlot(p, builtSlot(p, item.args.getOr(0, 0)), item.target);
}

// Expand a typed expression handle at each use. Only explicit locals share
// values. An inline body gets a separate lowering state and return join.
@private func builtValue(p: Projection, id: Int, depth: Int) -> Void {
    let a = p.model;
    if (a.issues.size() > 0) { return; }
    if (depth > 128 || p.events.size() >= 100000) { report(a, id, "IR expansion limit exceeded"); return; }
    let t = a.tree;
    let nodes = p.handles;
    let h = nodes.getOr(id, emptyHandle());
    if (h.op == "constant") {
        let literal = astGet(t, h.target, "value");
        emitStaged(p, id, h.ty, Int(literal.number), 1, 0);
        return;
    }
    if (h.op == "parameter" || h.op == "local" || h.op == "getField") {
        if (managed(a, h.ty)) { report(a, id, "Copy of managed value requires onBindingCopied"); return; }
        transfer(p, id, builtSlot(p, id), h.ty, "read");
        return;
    }
    if (h.op == "index") {
        let key = h.args.getOr(0, 0);
        let array = nodes.getOr(key, emptyHandle());
        let length = arrayLength(array.ty);
        if (length <= 0 || length > 1024) { report(a, id, "Unsupported indexed layout"); return; }
        builtValue(p, h.args.getOr(1, 0), depth + 1);
        emit(p, id, "write", id);
        guardIndex(p, id, 0, "Less");
        guardIndex(p, id, length, "GreaterEqual");
        let slots = makeSymbols();
        let base = builtSlot(p, key);
        for (let i = 0; i < length; i++) { slots.push(fieldSlot(p, base, -1 - i)); }
        accessPlace(p, id, Place(slots, id), h.ty, "read");
        return;
    }
    if (h.args.size() == 1 && h.op == "-") { emit(p, id, "int", 0); }
    let arity = 0;
    for (let i = 0; i < h.args.size(); i++) {
        let key = h.args.getOr(i, 0);
        let input = nodes.getOr(key, emptyHandle());
        builtValue(p, key, depth + 1);
        arity += transfer(p, id, 0, input.ty, "width");
    }
    if (h.op == "call") {
        emit(p, id, "arity", arity);
        emit(p, id, "call" + resultKind(p, id, h.ty), h.target);
    } else if (h.op == "inline") {
        let width = transfer(p, id, 0, h.ty, "width");
        emit(p, id, "inlineBegin", arity);
        let inner = Projection(makeCleanups(), p.handles, a, p.file, p.events, makeFieldSlots(), stringBuilder(), width, 0, 0, makeSymbols());
        if (kindOf(t, h.target) != "FunctionDecl") {
            closureBody(inner, h.target);
            emit(p, id, "inlineEnd", width);
            return;
        }
        let params = parameters(t, h.target);
        for (let i = params.size() - 1; i >= 0; i--) {
            let param = params.getOr(i, 0);
            transfer(inner, param, param, a.types.getOr(param, ""), "write");
        }
        functionBody(inner, h.target, h.ty);
        emit(p, id, "inlineEnd", width);
    } else if (h.op == "!") {
        emit(p, id, "bool", 0);
        emit(p, id, "Equal");
    } else { emit(p, id, operation(h.op)); }
}

@private func generatedBody(p: Projection, site: Int, def: IRHandle) -> Void {
    let a = p.model;
    let t = a.tree;
    let nodes = p.handles;
    if (def.owner == 0) {
        let fn = def.target;
        emit(p, site, resultKind(p, site, annotation(t, fn, "result")), site);
        let params = parameters(t, fn);
        for (let i = 0; i < params.size(); i++) {
            let param = params.getOr(i, 0);
            transfer(p, param, param, a.types.getOr(param, ""), "param");
        }
        functionBody(p, fn, annotation(t, fn, "result"));
        return;
    }
    let draft = nodes.getOr(def.owner, emptyHandle());
    emit(p, site, resultKind(p, site, draft.ty), site);
    let regions = makeSymbols();
    for (let i = 0; i < draft.args.size() && a.issues.size() == 0; i++) {
        let id = draft.args.getOr(i, 0);
        let h = nodes.getOr(id, emptyHandle());
        let x = h.args.getOr(0, 0);
        let input = nodes.getOr(x, emptyHandle());
        if (h.op == "parameter") { transfer(p, id, id, h.ty, "param"); own(p, id, h.ty, 0); }
        else if (h.op == "local") {
            if (managed(a, h.ty)) { report(a, site, "Builder local requires explicit lifecycle support"); return; }
            builtValue(p, x, 0);
            transfer(p, id, id, h.ty, "write");
        }
        else if (h.op == "store") {
            builtValue(p, h.args.getOr(1, 0), 0);
            transfer(p, id, x, input.ty, "write");
        }
        else if (h.op == "emit") {
            builtValue(p, x, 0);
            if (input.op == "call" || input.op == "inline") { discardResult(p, id, input.ty); }
            else { transfer(p, id, 0, input.ty, "discard"); }
        }
        else if (h.op == "loop") {
            regions.push(id);
            emit(p, id, "While", id);
            builtValue(p, x, 0);
            emit(p, id, "body");
        } else if (h.op == "branch") {
            regions.push(0);
            builtValue(p, x, 0);
            emit(p, id, "if");
        } else if (h.op == "end") {
            let last = regions.size() - 1;
            let label = regions.getOr(last, 0);
            regions.removeAt(last);
            if (label == 0) { emit(p, id, "else"); emit(p, id, "end"); }
            else { emit(p, id, "step"); emit(p, id, "back", label); }
        } else if (h.op == "ret") {
            if (x != 0) { builtValue(p, x, 0); }
            unwind(p, 0, 0, 0);
            emit(p, id, "return");
        }
        else { report(a, id, "Invalid generated statement"); }
    }
}

func lowerSource(a: Analysis, files: SourceFiles, program: ScalarProgram) -> FlowCheck {
    let streams = makeEventStreams();
    let t = a.tree;
    for (let i = 0; i < a.functions.size() && a.issues.size() == 0; i++) {
        let fn = a.functions.getOr(i, 0);
        // Direct compile-time calls have already been replaced by scalar values.
        if (hasModifier(t, fn, "comptime") || fnParts(annotation(t, fn, "result")).size() != 0) { continue; }
        let file = files.getOr(fileOf(t, fn) - 1, SourceFile("", "", 0, makeLineStarts(), false));
        let p = Projection(makeCleanups(), a.stages.ir.nodes, a, file, makeEvents(), makeFieldSlots(), stringBuilder(), -1, 0, 0, makeSymbols());
        let result = annotation(t, fn, "result");
        let body = childOf(t, fn, "body");
        let params = parameters(t, fn);
        let output = body == 0 && declName(t, fn) == "putchar" && result == "Int" &&
            params.size() == 1 && annotation(t, params.getOr(0, 0), "type") == "Int";
        if (body == 0 && !output) {
            report(a, fn, "Expected a function definition");
            break;
        }
        emit(p, fn, resultKind(p, fn, result), fn);
        for (let j = 0; j < params.size(); j++) {
            let param = params.getOr(j, 0);
            transfer(p, param, param, a.types.getOr(param, ""), "param");
        }
        if (output) {
            emit(p, fn, "read", params.getOr(0, 0));
            emit(p, fn, "putchar");
            emit(p, fn, "return");
        } else { functionBody(p, fn, result); }
        if (!streams.push(p.events)) { report(a, fn, "Cannot allocate scalar function"); }
    }
    let ir = a.stages.ir;
    for (let i = 0; i < ir.functions.size() && a.issues.size() == 0; i++) {
        let site = ir.functions.getOr(i, 0);
        let generated = ir.nodes.getOr(site, emptyHandle());
        let plan = a.stages.plans.getOr(site, ir);
        let def = plan.nodes.getOr(generated.owner, emptyHandle());
        let file = files.getOr(fileOf(t, site) - 1, SourceFile("", "", 0, makeLineStarts(), false));
        let p = Projection(makeCleanups(), plan.nodes, a, file, makeEvents(), makeFieldSlots(), stringBuilder(), -1, def.target, site, def.args);
        generatedBody(p, site, def);
        if (!streams.push(p.events)) { report(a, site, "Cannot allocate generated function"); }
    }
    for (let i = 0; i < a.stages.closures.size() && a.issues.size() == 0; i++) {
        let site = a.stages.closures.getOr(i, 0);
        let file = files.getOr(fileOf(t, site) - 1, SourceFile("", "", 0, makeLineStarts(), false));
        let p = Projection(makeCleanups(), a.stages.ir.nodes, a, file, makeEvents(), makeFieldSlots(), stringBuilder(), -1, 0, 0, makeSymbols());
        closureBody(p, site);
        if (!streams.push(p.events)) { report(a, site, "Cannot allocate generated function"); }
    }
    if (a.issues.size() != 0) {
        let issue = a.issues.getOr(0, Issue(0, ""));
        return FlowCheck(false, -1, -1, issue.message, 0);
    }
    return lowerEvents(streams, program);
}
