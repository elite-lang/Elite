import library.compiler.dispatch;
import compiler.ir.typed.Objects;
import compiler.typesystem.inference.Shapes;
import compiler.ir.flow;
import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.source;
import compiler.ir.ssa.Scalar;
import compiler.analysis.dataflow;
import std.strings;

specialize FieldSlots = std.Map(String, Int);

// Source bindings and overload targets use B6 declaration IDs. Field slots are local to one function.
struct Projection {
    let model: Analysis;
    let file: SourceFile;
    let events: Events;
    let fields: FieldSlots;
    let layout: std.Vector(UInt8);
    let owned: Symbols;
    let loops: NodeRefs;
}

@private func emit(p: Projection, id: Int, op: String, arg: Int = 0) -> Void {
    let node = astNode(p.model.tree, id);
    let pos = locate(p.file, node.span.begin);
    if (!p.events.push(Event(op, arg, 0, FlowLocation(pos.line, pos.column)))) {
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

// All views carry the same arena offset. Only the static method set changes.
@private func representation(a: Analysis, ty: String) -> String {
    if (ty == "Int" || ty == "Bool") { return ty; }
    for (let i = 0; i < a.records.size(); i++) {
        let decl = a.records.getOr(i, 0);
        if (objectKind(kindOf(a.tree, decl)) && declName(a.tree, decl) == ty) { return "Int"; }
    }
    return ty;
}

@private func objectField(a: Analysis, id: Int) -> Int {
    let field = a.bindings.getOr(childOf(a.tree, id, "member"), 0);
    if (kindOf(a.tree, a.bindings.getOr(field, 0)) == "OOClassDecl") { return field; }
    return 0;
}

// Object expressions transfer one reference to their consumer. Method
// receivers follow the same convention as other parameters. Field access
// borrows self without producing an extra managed value.
@private func ownership(p: Projection, id: Int, release: Bool) -> Void {
    let binding = p.model.tree.nodes.size() + p.model.instances.size() + 1;
    if (release) { binding++; }
    emit(p, id, "arity", 1);
    emit(p, id, "callInt", binding);
    if (release) { emit(p, id, "discard"); }
}

@private func cleanup(p: Projection, id: Int, start: Int) -> Void {
    for (let i = p.owned.size() - 1; i >= start; i--) {
        emit(p, id, "read", p.owned.getOr(i, 0));
        ownership(p, id, true);
    }
}

@private func closeScope(p: Projection, id: Int, start: Int) -> Void {
    if (p.owned.size() == start) { return; }
    emit(p, id, "fallthrough");
    cleanup(p, id, start);
    emit(p, id, "finish");
    while (p.owned.size() > start) { p.owned.removeAt(p.owned.size() - 1); }
}

// Constructors leave all leaves on the stack in declaration order. Store
// in reverse order so that the entire RHS is evaluated before any mutation.
@private func transfer(p: Projection, id: Int, slot: Int, raw: String, op: String, depth: Int = 0) -> Int {
    let ty = representation(p.model, raw);
    let a = p.model;
    if (a.issues.size() != 0) { return 0; }
    if (ty == "Int" || ty == "Bool") {
        if (raw != ty) {
            if (op == "read") {
                emit(p, id, "read", slot);
                ownership(p, id, false);
                return 1;
            }
            if (op == "discard") { ownership(p, id, true); return 1; }
            if (op == "replace") {
                emit(p, id, "read", slot);
                ownership(p, id, true);
            }
            if (op == "write" || op == "param") { p.owned.push(slot); }
        }
        if (op == "replace") { emit(p, id, "write", slot); }
        else if (op == "param") { emit(p, id, "param" + ty, slot); }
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
    if (depth >= a.records.size() || depth >= 64) {
        report(a, id, "Recursive or unsupported record layout: " + ty);
        return 0;
    }
    let node = astNode(a.tree, body);
    let count = 0;
    for (let i = 0; i < node.count && a.issues.size() == 0; i++) {
        let index = i;
        if (op == "write" || op == "replace" || op == "discard") { index = node.count - 1 - i; }
        let field = astAt(a.tree, body, index).child;
        let child = 0;
        if (op != "width" && op != "discard" && op != "layout") { child = fieldSlot(p, slot, field); }
        count += transfer(p, id, child, a.types.getOr(field, ""), op, depth + 1);
        if (count > 1024) { report(a, id, "Record exceeds 1024 scalar fields"); }
    }
    return count;
}

@private func resultKind(p: Projection, id: Int, raw: String) -> String {
    let ty = representation(p.model, raw);
    if (ty == "Int" || ty == "Bool") { return ty; }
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

@private func semanticOperand(p: Projection, id: Int, base: Int, handle: Int) -> Void {
    if (handle == id) { originalExpression(p, id); return; }
    if (handle > 0) { expression(p, handle); return; }
    let op = p.model.meta.operations.getOr(base - handle - 1, SemanticOp("", 0, 0, 0, 0, 0));
    if (op.op == "Int") { emit(p, id, "int", op.x); return; }
    if (op.op == "Bool") { emit(p, id, "bool", op.x); return; }
    let code = operation(op.op);
    if (code == "") { report(p.model, id, "Unsupported scalar operator " + op.op); return; }
    semanticOperand(p, id, base, op.x);
    semanticOperand(p, id, base, op.y);
    emit(p, id, code);
}

@private func expression(p: Projection, id: Int) -> Void {
    let end = p.model.meta.edits.getOr(id, 0);
    if (end == 0) { originalExpression(p, id); return; }
    let op = p.model.meta.operations.getOr(end - 1, SemanticOp("", 0, 0, 0, 0, 0));
    semanticOperand(p, id, op.base, op.base - end);
}

@private func originalExpression(p: Projection, id: Int) -> Void {
    let a = p.model;
    if (a.issues.size() != 0) { return; }
    let t = a.tree;
    let node = astNode(t, id);
    let kind = node.kind;
    let ty = representation(a, a.types.getOr(id, ""));
    if (ty == "Void" && kind == "CallExpr") { ty = "Int"; }
    if (ty != "Int" && ty != "Bool") {
        if (recordBody(a, id, ty) == 0) { return; }
    }
    if (kind == "IntLiteral" || kind == "BoolLiteral") {
        let literal = astGet(t, id, "value");
        if (kind == "IntLiteral") { emit(p, id, "int", Int(literal.number)); }
        else { emit(p, id, "bool", Int(literal.number)); }
        return;
    }
    if (kind == "MemberExpr" && objectField(a, id) != 0) {
        emit(p, id, "read", place(p, childOf(t, id, "object")));
        emit(p, id, "arity", 1);
        emit(p, id, "call" + ty, objectField(a, id));
        return;
    }
    if (kind == "Identifier" || kind == "MemberExpr") {
        transfer(p, id, place(p, id), a.types.getOr(id, ""), "read");
        return;
    }
    if (kind == "CallExpr") {
        let callee = childOf(t, id, "callee");
        let fn = a.bindings.getOr(callee, 0);
        if (kindOf(t, fn) == "OOClassDecl") {
            let fields = objectFields(a, fn);
            let values = constructorValues(a, id, fields);
            for (let i = 0; i < fields.size(); i++) {
                let value = values.getOr(i, 0);
                if (value == 0) { value = childOf(t, fields.getOr(i, 0), "initializer"); }
                expression(p, value);
            }
            emit(p, id, "arity", fields.size());
            emit(p, id, "callInt", fn);
            return;
        }
        let constructor = kindOf(t, fn) == "StructDecl";
        if (fn == 0 || (!constructor && kindOf(t, fn) != "FunctionDecl")) {
            report(a, id, "Expected a direct call or plain record constructor");
            return;
        }
        let count = 0;
        let arity = 0;
        let target = fn;
        if (a.calls.contains(callee)) { target = t.nodes.size() + 1 + a.calls.getOr(callee, 0); }
        if (objectKind(kindOf(t, a.bindings.getOr(fn, 0)))) {
            let receiver = childOf(t, callee, "object");
            expression(p, receiver);
            arity = 1;
            if (textOf(t, receiver, "name") != "super") { target = childOf(t, fn, "name"); }
        }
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
        let formals = parameters(t, fn);
        let expected = 0;
        for (let i = 0; i < formals.size(); i++) {
            if (annotation(t, formals.getOr(i, 0), "type") != "Type") { expected++; }
        }
        if (count != expected) {
            report(a, id, "Scalar calls require all arguments");
            return;
        }
        emit(p, id, "arity", arity);
        emit(p, id, "call" + resultKind(p, id, ty), target);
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
        let field = objectField(a, target);
        if (field != 0) {
            emit(p, id, "read", place(p, childOf(t, target, "object")));
            emit(p, id, "write", id);
            if (kind == "PostfixExpr") {
                emit(p, id, "read", id);
                emit(p, id, "arity", 1);
                emit(p, id, "call" + ty, field);
            }
            emit(p, id, "read", id);
            if (op != "=") {
                emit(p, id, "read", id);
                emit(p, id, "arity", 1);
                emit(p, id, "call" + ty, field);
            }
            if (kind == "PostfixExpr") { emit(p, id, "int", 1); }
            else { expression(p, childOf(t, id, "value")); }
            if (op != "=") { emit(p, id, code); }
            emit(p, id, "arity", 2);
            emit(p, id, "call" + ty, childOf(t, field, "name"));
            if (kind == "PostfixExpr") { emit(p, id, "discard"); }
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
        let raw = a.types.getOr(id, "");
        transfer(p, id, slot, raw, "replace");
        if (kind == "AssignExpr") { transfer(p, id, slot, raw, "read"); }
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
        let start = p.owned.size();
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            statement(p, item.child, loop);
        }
        closeScope(p, id, start);
    } else if (kind == "ReturnStmt") {
        if (childOf(t, id, "value") == 0) { emit(p, id, "int", 0); }
        else { expression(p, childOf(t, id, "value")); }
        cleanup(p, id, 0);
        emit(p, id, "return");
    } else if (kind == "VarDecl" || kind == "ConstDecl") {
        let init = childOf(t, id, "initializer");
        if (init == 0) { report(a, id, "Scalar locals require an initializer"); return; }
        expression(p, init);
        transfer(p, id, id, a.types.getOr(id, ""), "write");
    } else if (kind == "ExprStmt") {
        let expr = childOf(t, id, "expression");
        expression(p, expr);
        if (a.types.getOr(expr, "") == "Void") { emit(p, expr, "discard"); }
        else { transfer(p, expr, expr, a.types.getOr(expr, ""), "discard"); }
    } else if (kind == "IfStmt") {
        expression(p, childOf(t, id, "condition"));
        emit(p, id, "if");
        statement(p, childOf(t, id, "thenBranch"), loop);
        emit(p, id, "else");
        let other = childOf(t, id, "elseBranch");
        if (other != 0) { statement(p, other, loop); }
        emit(p, id, "end");
    } else if (kind == "WhileStmt" || kind == "ForStmt") {
        let start = p.owned.size();
        if (kind == "ForStmt") { statement(p, childOf(t, id, "init"), loop); }
        p.loops.put(id, p.owned.size());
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
        closeScope(p, id, start);
    } else if (kind == "BreakStmt" || kind == "ContinueStmt") {
        cleanup(p, id, p.loops.getOr(loop, 0));
        emit(p, id, kind, loop);
    } else { report(a, id, "Unsupported scalar statement " + kind); }
}

// The member declaration identifies the implementation or field getter.
// Its identifier node provides a distinct binding for dispatch or a setter.
@private func objectSignatures(a: Analysis, helpers: Signatures, functions: Symbols) -> Void {
    let t = a.tree;
    for (let i = 0; i < a.records.size(); i++) {
        let owner = a.records.getOr(i, 0);
        let kind = kindOf(t, owner);
        if (!objectKind(kind)) { continue; }
        if (kind == "OOClassDecl") {
            let fields = objectFields(a, owner);
            let args = makeSlotTypes();
            for (let j = 0; j < fields.size(); j++) {
                args.push(representation(a, annotation(t, fields.getOr(j, 0), "type")));
            }
            helpers.push(ScalarSignature(owner, "Int", args));
        }
        let body = childOf(t, owner, "body");
        let members = astNode(t, body);
        for (let j = 0; j < members.count; j++) {
            let member = astAt(t, body, j);
            let id = member.child;
            let args = makeSlotTypes();
            args.push("Int");
            let result = representation(a, annotation(t, id, "result"));
            if (kindOf(t, id) == "VarDecl") {
                result = representation(a, annotation(t, id, "type"));
                helpers.push(ScalarSignature(id, result, args.clone()));
                args.push(result);
            } else {
                if (kind == "OOClassDecl") { functions.push(id); }
                if (result == "Void") { result = "Int"; }
                let params = parameters(t, id);
                for (let k = 0; k < params.size(); k++) {
                    args.push(representation(a, annotation(t, params.getOr(k, 0), "type")));
                }
            }
            for (let k = 0; k < args.size(); k++) {
                let ty = args.getOr(k, "");
                if (ty != "Int" && ty != "Bool") { report(a, id, "Unsupported object argument type: " + ty); return; }
            }
            if (result != "Int" && result != "Bool") { report(a, id, "Unsupported object result type: " + result); return; }
            helpers.push(ScalarSignature(childOf(t, id, "name"), result, args));
        }
    }
}

func lowerObjectSource(a: Analysis, files: SourceFiles, program: ScalarProgram) -> FlowCheck {
    let streams = makeEventStreams();
    let t = a.tree;
    let helpers = makeSignatures();
    let functions = makeSymbols();
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (!inferencePolicyFunction(a, fn) && !a.names.metadata.contains(fn)) { functions.push(fn); }
    }
    objectSignatures(a, helpers, functions);
    if (helpers.size() > 0) {
        let slot = makeSlotTypes();
        slot.push("Int");
        let retain = t.nodes.size() + a.instances.size() + 1;
        helpers.push(ScalarSignature(retain, "Int", slot));
        helpers.push(ScalarSignature(retain + 1, "Int", slot));
    }
    for (let i = 0; i < functions.size() + a.instances.size() && a.issues.size() == 0; i++) {
        let fn = functions.getOr(i, 0);
        let binding = fn;
        let model = a;
        let actual = makeTypeArgs();
        if (i >= functions.size()) {
            let index = i - functions.size();
            let item = a.instances.getOr(index, specialization(0, makeTypeArgs()));
            fn = item.fn;
            actual = item.actual;
            binding = t.nodes.size() + 1 + index;
            model = Analysis(a.cells, a.captures, a.meta, a.names, a.rules, a.instances, item.calls, a.imports, a.policies, t, item.types,
                             item.bindings, a.functions, a.records, a.layouts, a.constants, a.issues, a.clones, a.owners, a.providers, a.lives, a.revisions, a.templates);
        } else {
            let formals = parameters(t, fn);
            let generic = false;
            for (let j = 0; j < formals.size(); j++) {
                if (annotation(t, formals.getOr(j, 0), "type") == "Type") { generic = true; }
            }
            if (generic) { continue; }
        }
        let file = files.getOr(fileOf(t, fn) - 1, SourceFile("", "", 0, makeLineStarts(), false));
        let p = Projection(model, file, makeEvents(), makeFieldSlots(), std.Vector(UInt8)(), makeSymbols(), makeNodeRefs());
        let result = applyTypes(actual, annotation(t, fn, "result"));
        let body = childOf(t, fn, "body");
        if (body == 0) {
            report(a, fn, "Expected a function definition");
            break;
        }
        if (result == "Void") { emit(p, fn, "Int", binding); }
        else { emit(p, fn, resultKind(p, fn, result), binding); }
        let owner = a.bindings.getOr(fn, 0);
        if (kindOf(t, owner) == "OOClassDecl") { emit(p, fn, "paramInt", owner); p.owned.push(owner); }
        let params = parameters(t, fn);
        for (let j = 0; j < params.size(); j++) {
            let param = params.getOr(j, 0);
            if (annotation(t, param, "type") != "Type") { transfer(p, param, param, model.types.getOr(param, ""), "param"); }
        }
        statement(p, body, 0);
        if (result == "Void") {
            emit(p, fn, "fallthrough");
            cleanup(p, fn, 0);
            emit(p, fn, "int", 0);
            emit(p, fn, "return");
            emit(p, fn, "finish");
        }
        if (!streams.push(p.events)) { report(a, fn, "Cannot allocate scalar function"); }
    }
    if (a.issues.size() != 0) {
        let issue = a.issues.getOr(0, Issue(0, ""));
        return FlowCheck(false, -1, -1, issue.message, 0);
    }
    return linkEvents(streams, program, helpers);
}

// A field keeps the same slot in each derived layout. Methods dispatch
// through the concrete receiver's implementation of the declared name.
func objectIR(a: Analysis) -> ObjectIR {
    let t = a.tree;
    let model = dispatchModel();
    let retain = t.nodes.size() + a.instances.size() + 1;
    let ir = ObjectIR(makeObjectLayouts(), makeAssigned(), makeNodeRefs(), makeNodeRefs(),
                      makeDispatchTables(), retain, retain + 1);
    for (let i = 0; i < a.records.size(); i++) {
        let owner = a.records.getOr(i, 0);
        if (kindOf(t, owner) != "OOClassDecl") { continue; }
        let methods = makeMethodBindings();
        let body = childOf(t, owner, "body");
        let members = astNode(t, body);
        for (let j = 0; j < members.count; j++) {
            let method = astAt(t, body, j).child;
            if (kindOf(t, method) == "FunctionDecl") { methods.put(declName(t, method), method); }
        }
        registerReceiver(model, owner, parentOf(a, owner), methods);
        let fields = objectFields(a, owner);
        ir.fields.put(owner, fields);
        for (let j = 0; j < fields.size(); j++) {
            let field = fields.getOr(j, 0);
            let ty = annotation(t, field, "type");
            if (representation(a, ty) != ty) { ir.managed.add(field); }
            ir.getters.put(field, j + 2);
            ir.setters.put(childOf(t, field, "name"), field);
        }
    }
    for (let i = 0; i < a.records.size(); i++) {
        let owner = a.records.getOr(i, 0);
        if (!objectKind(kindOf(t, owner))) { continue; }
        let body = childOf(t, owner, "body");
        let members = astNode(t, body);
        for (let j = 0; j < members.count; j++) {
            let method = astAt(t, body, j).child;
            if (kindOf(t, method) != "FunctionDecl") { continue; }
            let targets = makeDispatchTargets();
            for (let k = 0; k < ir.fields.size(); k++) {
                let leaf = ir.fields.keyOr(k, 0);
                if (projectsTo(a, leaf, owner)) {
                    targets.put(leaf, resolveMethod(model, leaf, declName(t, method)));
                }
            }
            ir.targets.put(childOf(t, method, "name"), targets);
        }
    }
    return ir;
}
