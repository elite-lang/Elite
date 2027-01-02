import compiler.ast.Tree;
import std.strings;
import compiler.translater.declarations.Scope;

// The scalar CFG rejects an instruction after an unconditional return.
@private func endsInReturn(t: AstTree, id: Int) -> Bool {
    let node = astNode(t, id);
    if (node.kind == "ReturnStmt") { return true; }
    if (node.kind == "Block" && node.count > 0) {
        return endsInReturn(t, astAt(t, id, node.count - 1).child);
    }
    if (node.kind == "IfStmt") {
        return endsInReturn(t, childOf(t, id, "thenBranch")) && endsInReturn(t, childOf(t, id, "elseBranch"));
    }
    return false;
}

// Match IRTranslate's standalone script rule. Imports stay at module scope;
// all executable statements, including variable declarations, are locals of
// the synthetic main. Keep their original node IDs and diagnostic ranges.
func scriptEntry(t: AstTree, root: Int) -> AstResult {
    let program = astNode(t, root);
    let outer = makeAstValues();
    let body = makeAstValues();
    let imported = false;
    let executable = false;
    for (let i = 0; i < program.count; i++) {
        let item = astAt(t, root, i);
        let kind = kindOf(t, item.child);
        if (objectKind(kind) || kind == "NamespaceDecl" || kind == "VisibleDecl" || kind == "ExpansionDecl" ||
            kind == "GenericStructDecl" || kind == "RecordSpecialization" || kind == "FunctionDecl" ||
            kind == "UnionDecl" || kind == "StructDecl" || kind == "EnumDecl") {
            return AstResult(root, "");
        }
        if (kind == "ImportDecl") { imported = true; outer.push(item); }
        else if (kind == "MacroDecl") { outer.push(item); }
        else {
            if (kind != "VarDecl") { executable = true; }
            body.push(item);
        }
    }
    if (imported && !executable) { return AstResult(root, ""); }

    // Falling off the end returns 0, after the script block's cleanups.
    let span = program.span;
    let last = body.getOr(body.size() - 1, astChild("", 0));
    if (!endsInReturn(t, last.child)) {
        let end = AstSpan(span.file, span.end, span.end);
        let zero = makeAstValues();
        zero.push(astInteger("value", Int64(0)));
        let ret = makeAstValues();
        ret.push(astChild("value", astMake(t, "IntLiteral", end, zero).id));
        body.push(astChild("statements", astMake(t, "ReturnStmt", end, ret).id));
    }
    let name = makeAstValues();
    name.push(astText("name", "main"));
    let result = makeAstValues();
    result.push(astText("name", "Int"));
    let fn = makeAstValues();
    fn.push(astChild("name", astMake(t, "Identifier", span, name).id));
    fn.push(astChild("result", astMake(t, "NamedType", span, result).id));
    fn.push(astChild("body", astMake(t, "Block", span, body).id));
    outer.push(astChild("statements", astMake(t, "FunctionDecl", span, fn).id));
    return astRebuild(t, root, outer);
}

// A lambda with a single final return has the same value semantics as a
// block with a tail expression. Keep non-tail returns for normal diagnostics.
@private func tailResult(t: AstTree, id: Int) -> AstResult {
    let body = childOf(t, id, "body");
    let block = astNode(t, body);
    if (block.count == 0) { return AstResult(id, ""); }
    let last = astAt(t, body, block.count - 1).child;
    let value = childOf(t, last, "value");
    if (kindOf(t, last) != "ReturnStmt" || value == 0) { return AstResult(id, ""); }
    let statements = makeAstValues();
    for (let i = 0; i < block.count - 1; i++) { statements.push(astAt(t, body, i)); }
    let prefix = astRebuild(t, body, statements);
    if (prefix.error != "") { return prefix; }
    let fields = makeAstValues();
    fields.push(astChild("body", prefix.id));
    fields.push(astChild("result", value));
    let result = astMake(t, "BlockExpr", astNode(t, id).span, fields);
    if (result.error != "") { return result; }
    return valueCleanups(t, result.id);
}

// Split a value block at each deferred expression, from right to left.
// The inner block evaluates its tail before cleanup. The action remains in
// the scope where it was registered, so later shadows cannot capture it.
@private func valueCleanups(t: AstTree, id: Int) -> AstResult {
    let body = childOf(t, id, "body");
    let block = astNode(t, body);
    let end = block.count;
    let tail = childOf(t, id, "result");
    let suffix = makeAstValues();
    for (let i = block.count - 1; i >= 0; i--) {
        let stmt = astAt(t, body, i).child;
        if (kindOf(t, stmt) != "DeferStmt") { continue; }
        let action = childOf(t, stmt, "action");
        if (kindOf(t, action) != "ExprStmt") { continue; }
        let inner = makeAstValues();
        for (let j = i + 1; j < end; j++) { inner.push(astAt(t, body, j)); }
        for (let j = 0; j < suffix.size(); j++) { inner.push(suffix.getOr(j, astChild("", 0))); }
        let fields = makeAstValues();
        fields.push(astChild("body", astRebuild(t, body, inner).id));
        fields.push(astChild("result", tail));
        let value = astRebuild(t, id, fields);
        if (value.error != "") { return value; }

        // '$' is not a source identifier character.
        let name = makeAstValues();
        name.push(astText("name", "$result" + toString(stmt)));
        let span = astNode(t, stmt).span;
        let local = makeAstValues();
        local.push(astChild("name", astMake(t, "Identifier", span, name).id));
        local.push(astChild("initializer", value.id));
        suffix.clear();
        suffix.push(astChild("statements", astMake(t, "VarDecl", span, local).id));
        suffix.push(astChild("statements", action));
        tail = astMake(t, "Identifier", span, name).id;
        end = i;
    }
    if (end == block.count) { return AstResult(id, ""); }
    let prefix = makeAstValues();
    for (let i = 0; i < end; i++) { prefix.push(astAt(t, body, i)); }
    for (let i = 0; i < suffix.size(); i++) { prefix.push(suffix.getOr(i, astChild("", 0))); }
    let result = makeAstValues();
    result.push(astChild("body", astRebuild(t, body, prefix).id));
    result.push(astChild("result", tail));
    return astRebuild(t, id, result);
}

@private func normalizeValues(t: AstTree, id: Int) -> AstResult {
    let node = astNode(t, id);
    if (node.kind == "QuoteExpr" || node.count == 0) { return AstResult(id, ""); }
    let fields = makeAstValues();
    let changed = false;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.child != 0) {
            let next = normalizeValues(t, item.child);
            if (next.error != "") { return next; }
            if (node.kind == "LambdaExpr" && item.field == "body" && kindOf(t, next.id) == "EffectExpr") {
                next = tailResult(t, next.id);
                if (next.error != "") { return next; }
            }
            if (next.id != item.child) {
                item = astChild(item.field, next.id);
                changed = true;
            }
        }
        fields.push(item);
    }
    let result = AstResult(id, "");
    if (changed) { result = astRebuild(t, id, fields); }
    if (node.kind == "BlockExpr" && result.error == "") { return valueCleanups(t, result.id); }
    return result;
}

func normalizeReturns(t: AstTree, root: Int, first: Int) -> AstResult {
    for (let i = root; i >= first; i--) {
        let kind = kindOf(t, i);
        if (kind == "EffectExpr" || kind == "DeferStmt") { return normalizeValues(t, root); }
    }
    return AstResult(root, "");
}
