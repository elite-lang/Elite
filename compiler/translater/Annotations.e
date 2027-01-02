import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;

// Annotation handlers are module-local. Enter actions are ordinary prefix
// calls and exit actions share the existing LIFO cleanup stack.
@private func annotatedBody(t: AstTree, fn: Int, rules: ElementIds) -> AstResult {
    let node = astNode(t, fn);
    let body = childOf(t, fn, "body");
    let prefix = makeAstValues();
    for (let i = 0; i < node.count; i++) {
        let mod = astAt(t, fn, i);
        if (mod.field != "modifiers") { continue; }
        let rule = rules.getOr(textOf(t, mod.child, "name"), 0);
        if (rule == 0) { continue; }
        let span = astNode(t, mod.child).span;
        let call = makeAstValues();
        let name = makeAstValues();
        name.push(astText("name", textOf(t, childOf(t, rule, "handler"), "name")));
        call.push(astChild("callee", astMake(t, "Identifier", span, name).id));
        let expr = makeAstValues();
        expr.push(astChild("expression", astMake(t, "CallExpr", span, call).id));
        let action = astMake(t, "ExprStmt", span, expr);
        if (textOf(t, childOf(t, rule, "event"), "name") == "onExit") {
            let fields = makeAstValues();
            fields.push(astChild("action", action.id));
            action = astMake(t, "DeferStmt", span, fields);
        }
        if (action.error != "") { return action; }
        prefix.push(astChild("statements", action.id));
    }
    if (prefix.size() == 0) { return AstResult(fn, ""); }
    if (body == 0) { return AstResult(0, "Expected annotated function body"); }
    let block = astNode(t, body);
    for (let i = 0; i < block.count; i++) { prefix.push(astAt(t, body, i)); }
    let updated = astRebuild(t, body, prefix);
    if (updated.error != "") { return updated; }
    let fields = makeAstValues();
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, fn, i);
        if (item.field == "body") { item = astChild("body", updated.id); }
        fields.push(item);
    }
    return astRebuild(t, fn, fields);
}

func expandAnnotations(t: AstTree, root: Int) -> AstResult {
    let program = astNode(t, root);
    let rules = makeElementIds();
    for (let i = 0; i < program.count; i++) {
        let id = bareDecl(t, astAt(t, root, i).child);
        if (kindOf(t, id) != "AnnotationDecl") { continue; }
        let tag = declName(t, id);
        if (tag == "c" || tag == "$variadic" || tag == "public" || tag == "private" || tag == "comptime") {
            return AstResult(0, "Reserved modifier: @" + tag);
        }
        let event = textOf(t, childOf(t, id, "event"), "name");
        if (event != "onEnter" && event != "onExit") { return AstResult(0, "Unknown function event: " + event); }
        if (rules.contains(tag)) { return AstResult(0, "Duplicate annotation: @" + tag); }
        rules.put(tag, id);
    }
    if (rules.size() == 0) { return AstResult(root, ""); }
    for (let i = 0; i < rules.size(); i++) {
        let tag = rules.keyOr(i, "");
        let name = textOf(t, childOf(t, rules.getOr(tag, 0), "handler"), "name");
        let handler = 0;
        for (let j = 0; j < program.count; j++) {
            let fn = bareDecl(t, astAt(t, root, j).child);
            if (kindOf(t, fn) != "FunctionDecl" || declName(t, fn) != name) { continue; }
            if (handler != 0) { handler = 0; break; }
            handler = fn;
        }
        if (handler == 0 || hasModifier(t, handler, "comptime") || parameters(t, handler).size() != 0 ||
            annotation(t, handler, "result") != "Void") {
            return AstResult(0, "Expected local func() -> Void handler for @" + tag);
        }
        for (let j = 0; j < rules.size(); j++) {
            if (hasModifier(t, handler, rules.keyOr(j, ""))) { return AstResult(0, "Annotated handler for @" + tag); }
        }
    }
    let output = makeAstValues();
    for (let i = 0; i < program.count; i++) {
        let item = astAt(t, root, i);
        if (kindOf(t, bareDecl(t, item.child)) == "AnnotationDecl") { continue; }
        if (kindOf(t, bareDecl(t, item.child)) == "FunctionDecl") {
            let fn = annotatedBody(t, bareDecl(t, item.child), rules);
            if (fn.error != "") { return fn; }
            if (kindOf(t, item.child) == "VisibleDecl") {
                let fields = makeAstValues();
                fields.push(astAt(t, item.child, 0));
                fields.push(astChild("declaration", fn.id));
                let wrapped = astMake(t, "VisibleDecl", astNode(t, item.child).span, fields);
                if (wrapped.error != "") { return wrapped; }
                item = astChild(item.field, wrapped.id);
            } else {
                item = astChild(item.field, fn.id);
            }
        }
        output.push(item);
    }
    return astRebuild(t, root, output);
}
