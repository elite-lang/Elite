import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.typesystem.inference.Shapes;

@private func capturedNode(t: AstTree, id: Int, captures: TypeArgs) -> AstResult {
    let node = astNode(t, id);
    let fields = makeAstValues();
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if ((node.kind == "NamedType" || node.kind == "Identifier") && captures.contains(item.text)) {
            item = astText(item.field, captures.getOr(item.text, ""));
        } else if (item.child != 0) {
            let result = capturedNode(t, item.child, captures);
            if (result.error != "") { return result; }
            item = astChild(item.field, result.id);
        }
        fields.push(item);
    }
    // Each application needs fresh nodes for bindings and inferred types.
    return astMake(t, node.kind, node.span, fields);
}

func expandFunctionFactories(t: AstTree, root: Int) -> AstResult {
    let program = astNode(t, root);
    let factories = makeElementIds();
    for (let i = 0; i < program.count; i++) {
        let fn = bareDecl(t, astAt(t, root, i).child);
        if (kindOf(t, fn) != "FunctionDecl" || !hasModifier(t, fn, "comptime") ||
            annotation(t, fn, "result") != "Function") { continue; }
        let block = childOf(t, fn, "body");
        if (astNode(t, block).count != 2) { return AstResult(0, "Expected a nested function and its return"); }
        let nested = astAt(t, block, 0).child;
        let ret = astAt(t, block, 1).child;
        if (kindOf(t, nested) != "FunctionDecl" || kindOf(t, ret) != "ReturnStmt" ||
            textOf(t, childOf(t, ret, "value"), "name") != declName(t, nested)) {
            return AstResult(0, "Expected the nested function as factory result");
        }
        if (factories.contains(declName(t, fn))) { return AstResult(0, "Duplicate Function factory"); }
        factories.put(declName(t, fn), fn);
    }
    if (factories.size() == 0) { return AstResult(root, ""); }
    let output = makeAstValues();
    for (let i = 0; i < program.count; i++) {
        let item = astAt(t, root, i);
        let id = bareDecl(t, item.child);
        if (kindOf(t, id) == "FunctionDecl" && factories.getOr(declName(t, id), 0) == id) { continue; }
        if (kindOf(t, id) != "VarDecl") { output.push(item); continue; }
        let init = childOf(t, id, "initializer");
        if (kindOf(t, init) != "CallExpr") { output.push(item); continue; }
        let factory = factories.getOr(textOf(t, childOf(t, init, "callee"), "name"), 0);
        if (factory == 0) { output.push(item); continue; }
        let params = parameters(t, factory);
        if (astNode(t, init).count != params.size()+1) { return AstResult(0, "Wrong Function factory argument count"); }
        let nested = astAt(t, childOf(t, factory, "body"), 0).child;
        let captures = makeTypeArgs();
        let span = astNode(t, id).span;
        for (let j = 0; j < params.size(); j++) {
            let p = params.getOr(j, 0);
            let key = declName(t, p);
            let hidden = "$capture$" + declName(t, id) + "$" + key;
            if (captures.contains(key)) { return AstResult(0, "Duplicate factory parameter"); }
            captures.put(key, hidden);
            let label = makeAstValues();
            label.push(astText("name", hidden));
            let fields = makeAstValues();
            fields.push(astChild("name", astMake(t, "Identifier", span, label).id));
            fields.push(astChild("type", childOf(t, p, "type")));
            fields.push(astChild("initializer", astAt(t, init, j+1).child));
            let capture = astMake(t, "ConstDecl", span, fields);
            if (capture.error != "") { return capture; }
            output.push(astChild(item.field, capture.id));
        }
        let inner = parameters(t, nested);
        for (let j = 0; j < inner.size(); j++) { captures.erase(declName(t, inner.getOr(j, 0))); }
        captures.put(declName(t, nested), declName(t, id));
        let generated = capturedNode(t, nested, captures);
        if (generated.error != "") { return generated; }
        output.push(astChild(item.field, generated.id));
    }
    return astRebuild(t, root, output);
}
