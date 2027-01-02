import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import std.strings;

// Resolve edges before looking up any member, including forward references.
func linkObjects(s: Scope) -> Void {
    let a = s.analysis;
    let t = a.tree;
    for (let i = 0; i < a.records.size(); i++) {
        let owner = a.records.getOr(i, 0);
        if (fileOf(t, owner) != s.unit || kindOf(t, owner) != "OOClassDecl") { continue; }
        let node = astNode(t, owner);
        let seen = makeAssigned();
        for (let j = 0; j < node.count; j++) {
            let edge = astAt(t, owner, j);
            if (edge.field != "parent" && edge.field != "contracts") { continue; }
            let name = textOf(t, edge.child, "name");
            let target = recordFor(s, name);
            let kind = kindOf(t, target);
            if (!objectKind(kind) || fileOf(t, target) != s.unit) { report(a, edge.child, "Unknown OO type: " + name); return; }
            if (edge.field == "parent") {
                if (kind != "OOClassDecl") { report(a, edge.child, "Expected base class: " + name); return; }
            } else {
                if (kind != "OOInterfaceDecl") { report(a, edge.child, "Expected interface: " + name); return; }
                if (seen.contains(target)) { report(a, edge.child, "Duplicate interface: " + name); return; }
                seen.add(target);
            }
            a.bindings.put(edge.child, target);
        }
        let path = makeAssigned();
        let current = owner;
        while (current != 0) {
            if (path.contains(current)) { report(a, owner, "Inheritance cycle: " + declName(t, current)); return; }
            path.add(current);
            current = parentOf(a, current);
        }
    }
}

@private func sameSyntax(t: AstTree, left: Int, right: Int) -> Bool {
    if (left == right) { return true; }
    let x = astNode(t, left);
    let y = astNode(t, right);
    if (x.kind != y.kind || x.count != y.count) { return false; }
    for (let i = 0; i < x.count; i++) {
        let a = astAt(t, left, i);
        let b = astAt(t, right, i);
        if (a.field != b.field || a.text != b.text || a.number != b.number || !sameSyntax(t, a.child, b.child)) { return false; }
    }
    return true;
}

@private func sameMethod(t: AstTree, left: Int, right: Int) -> Bool {
    let x = parameters(t, left);
    let y = parameters(t, right);
    if (x.size() != y.size() || !sameSyntax(t, childOf(t, left, "result"), childOf(t, right, "result"))) { return false; }
    for (let i = 0; i < x.size(); i++) {
        if (!sameSyntax(t, childOf(t, x.getOr(i, 0), "type"), childOf(t, y.getOr(i, 0), "type"))) { return false; }
    }
    return true;
}

@private func receivers(a: Analysis, id: Int, allowed: Bool) -> Void {
    let t = a.tree;
    let node = astNode(t, id);
    if (node.kind == "Identifier" && !allowed) {
        let name = textOf(t, id, "name");
        if (name == "self" || name == "super") { report(a, id, "Expected member access on " + name); }
    }
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.child != 0) { receivers(a, item.child, node.kind == "MemberExpr" && item.field == "object"); }
    }
}

func validateObject(s: Scope, owner: Int) -> Void {
    let a = s.analysis;
    let t = a.tree;
    let body = childOf(t, owner, "body");
    let block = astNode(t, body);
    let contract = kindOf(t, owner) == "OOInterfaceDecl";
    let seen = makeTypeArgs();
    for (let i = 0; i < block.count; i++) {
        let item = astAt(t, body, i);
        let id = item.child;
        let name = declName(t, id);
        let label = declName(t, owner) + "." + name;
        let base = objectMember(a, parentOf(a, owner), name);
        let kind = kindOf(t, id);
        a.bindings.put(id, owner);
        a.bindings.put(childOf(t, id, "name"), id);
        if (kind == "VarDecl" && !contract) {
            if (base != 0 || seen.contains(name) || name == "self" || name == "super" || childOf(t, id, "type") == 0) {
                report(a, id, "Invalid or duplicate field: " + label); return;
            }
            let ty = annotation(t, id, "type");
            if (!knownType(s, ty) || ty == "Void") { report(a, id, "Unknown type: " + ty); return; }
            a.types.put(id, ty);
        } else {
            if (kind != "FunctionDecl") { report(a, id, "Expected method in " + declName(t, owner)); return; }
            if (seen.contains(name) || kindOf(t, base) == "VarDecl") { report(a, id, "Duplicate member: " + label); return; }
            let code = childOf(t, id, "body");
            if ((code == 0) != contract) { report(a, id, "Invalid method body: " + label); return; }
            receivers(a, code, false);
            let params = parameters(t, id);
            for (let j = 0; j < params.size(); j++) {
                let param = params.getOr(j, 0);
                let key = declName(t, param);
                if (key == "self" || key == "super" || childOf(t, param, "defaultValue") != 0) {
                    report(a, param, "Invalid method parameter: " + label); return;
                }
            }
            let marked = hasModifier(t, id, "override");
            let second = astGet(t, id, "modifiers", 1);
            if (second.child != 0 || (!marked && childOf(t, id, "modifiers") != 0)) {
                report(a, id, "Unsupported method modifier: " + label); return;
            }
            if (marked && base == 0) { report(a, id, "Nothing to override: " + label); return; }
            if (!marked && base != 0) { report(a, id, "Missing @override: " + label); return; }
            if (marked && !sameMethod(t, id, base)) { report(a, id, "Override signature mismatch: " + label); return; }
        }
        seen.put(name, kind);
    }
    let node = astNode(t, owner);
    for (let i = 0; i < node.count; i++) {
        let edge = astAt(t, owner, i);
        if (edge.field != "contracts") { continue; }
        let required = childOf(t, a.bindings.getOr(edge.child, 0), "body");
        let methods = astNode(t, required);
        for (let j = 0; j < methods.count; j++) {
            let method = astAt(t, required, j);
            let key = declName(t, method.child);
            let actual = objectMember(a, owner, key);
            let label = declName(t, owner) + "." + key;
            if (kindOf(t, actual) != "FunctionDecl") { report(a, owner, "Missing method: " + label); return; }
            if (!sameMethod(t, method.child, actual)) { report(a, owner, "Interface signature mismatch: " + label); return; }
        }
    }
}
