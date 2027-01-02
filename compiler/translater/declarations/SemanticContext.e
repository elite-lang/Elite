import compiler.ir.typed.Model;
import compiler.ast.Tree;
import compiler.translater.declarations.Scope;
import std.strings;
import compiler.typesystem.inference.Shapes;

@private func number(n: Int) -> RuleValue { return RuleValue("Int", "", n); }
@private func text(s: String) -> RuleValue { return RuleValue("String", s, 0); }
@private func failure(a: Analysis, id: Int, message: String) -> RuleValue {
    report(a, id, message);
    return RuleValue("error", "", 0);
}

func inputUses(a: Analysis, site: Int, base: Int, handle: Int) -> Int {
    if (handle == site) { return 1; }
    if (handle >= 0 || handle < base - a.meta.operations.size()) {
        report(a, site, "Invalid semantic IR handle");
        return -1;
    }
    return a.meta.operations.getOr(base - handle - 1, SemanticOp("", 0, 0, 0, 0, 0)).uses;
}

@private func build(a: Analysis, site: Int, base: Int, op: String, x: Int, y: Int) -> RuleValue {
    let ty = a.types.getOr(site, "");
    let ops = a.meta.operations;
    if (ops.size() - base >= 64) { return failure(a, site, "Semantic IR builder limit"); }
    let uses = 0;
    let cost = 1;
    if (op == "Int" || op == "Bool") {
        if (op != ty || (op == "Bool" && x != 0 && x != 1)) { return failure(a, site, "Semantic IR type mismatch"); }
    } else {
        if (ty != "Int" || len(op) != 1 || !contains("+-*&|^", op)) {
            return failure(a, site, "Unsupported semantic IR operation");
        }
        if (kindOf(a.tree, site) == "BinaryExpr" && x == childOf(a.tree, site, "left") &&
            y == childOf(a.tree, site, "right") && a.types.getOr(x, "") == "Int" && a.types.getOr(y, "") == "Int") {
            uses = 1;
        } else {
            uses = inputUses(a, site, base, x) + inputUses(a, site, base, y);
            if (a.issues.size() > 0) { return RuleValue("error", "", 0); }
        }
        let empty = SemanticOp("", 0, 0, 0, 0, 0);
        if (x < 0) { cost += ops.getOr(base - x - 1, empty).cost; } else { cost++; }
        if (y < 0) { cost += ops.getOr(base - y - 1, empty).cost; } else { cost++; }
        if (cost > 256) { return failure(a, site, "Semantic IR builder limit"); }
        if (uses > 1) { return failure(a, site, "Duplicated semantic IR input"); }
    }
    ops.push(SemanticOp(op, x, y, uses, base, cost));
    return number(base - ops.size());
}

func querySemantic(a: Analysis, site: Int, base: Int, method: String, x: RuleValue, y: RuleValue, z: RuleValue) -> RuleValue {
    if (method == "semanticBuild") {
        if (site < 0) { return failure(a, -site, "Read-only semantic check"); }
        return build(a, site, base, x.text, y.number, z.number);
    }
    let t = a.tree;
    let id = x.number;
    let key = y.text;
    let at = z.number;
    let node = astNode(t, id);
    let owner = site;
    if (owner < 0) { owner = -owner; }
    if (node.kind == "") { return failure(a, owner, "Invalid semantic node"); }
    if (method == "semanticText") {
        if (key == "kind") { return text(node.kind); }
        if (key == "type") { return text(a.types.getOr(id, "")); }
        if (key == "file") { return text(a.names.files.getOr(node.span.file, "")); }
        if (key == "name" && childOf(t, id, key) != 0) { return text(declName(t, id)); }
        return text(textOf(t, id, key));
    }
    if (key == "importCount" || key == "import") {
        let imports = a.imports.getOr(node.span.file, makeAssigned());
        if (key == "importCount") { return number(imports.size()); }
        if (at < 0 || at >= imports.size()) { return number(0); }
        return number(a.meta.roots.getOr(imports.getOr(at, 0), 0));
    }
    if (key == "typeDecl") {
        let scope = Scope(a, node.span.file, a.imports.getOr(node.span.file, makeAssigned()), makeSymbols(),
            makeAssigned(), "", false, true, loopPaths(false), makeTypeArgs(), makeNodeTypes());
        return number(recordFor(scope, a.types.getOr(id, "")));
    }
    if (key == "begin") { return number(node.span.begin); }
    if (key == "end") { return number(node.span.end); }
    if (key == "binding") {
        if (node.kind == "CallExpr") { return number(a.bindings.getOr(childOf(t, id, "callee"), 0)); }
        return number(a.bindings.getOr(id, 0));
    }
    let parents = a.meta.parents;
    if (key == "parent") { return number(parents.getOr(id, 0)); }
    if (key == "function" || key == "root" || key == "scope") {
        let n = id;
        while (parents.contains(n)) {
            if (key == "function" && kindOf(t, n) == "FunctionDecl") { return number(n); }
            if (key == "scope" && kindOf(t, n) == "Block") { return number(n); }
            n = parents.getOr(n, 0);
        }
        return number(n);
    }
    if (key == "count" || key == "child") {
        let count = 0;
        for (let i = 0; i < node.count; i++) {
            let child = astAt(t, id, i).child;
            if (child == 0) { continue; }
            if (key == "child" && count == at) { return number(child); }
            count++;
        }
        if (key == "count") { return number(count); }
        return number(0);
    }
    let item = astGet(t, id, key, at);
    if (item.child != 0) { return number(item.child); }
    return number(Int(item.number));
}
