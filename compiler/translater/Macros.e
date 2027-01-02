import compiler.ast.Tree;
import compiler.typesystem.inference.Shapes;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import std.strings;

// Source macros bind unevaluated argument syntax. Each frame remembers the
// caller's frame so nested, forwarded arguments retain the caller's bindings.
struct MacroFrame { let decl: Int; let call: Int; let parent: Int; }
specialize MacroFrames = std.SharedVector(MacroFrame);
struct MacroExpansion {
    let analysis: Analysis;
    let macros: Symbols;
    let frames: MacroFrames;
}

@private func imported(a: Analysis, unit: Int, owner: Int) -> Bool {
    return a.names.imports.contains(toString(unit) + ":" + toString(owner));
}

@private func findMacro(s: MacroExpansion, unit: Int, name: String) -> Int {
    let a = s.analysis;
    let found = 0;
    for (let i = 0; i < s.macros.size(); i++) {
        let id = s.macros.getOr(i, 0);
        if (declName(a.tree, id) != name) { continue; }
        let owner = fileOf(a.tree, id);
        if (owner == unit) { return id; }
        if (!imported(a, unit, owner)) { continue; }
        if (found != 0) { found = -1; }
        else { found = id; }
    }
    return found;
}

// A free call in the template can refer to a function imported by the macro's
// defining file. Bind its identifier to that file, without exposing the import
// to any of the caller's other expressions.
@private func templateCallee(a: Analysis, id: Int) -> AstResult {
    let t = a.tree;
    let unit = fileOf(t, id);
    let path = callName(t, id);
    let name = path;
    let split = rfind(path, ".");
    if (split > 0) { name = path[split + 1:len(path)]; }
    let owner = 0;
    let named = namedFunctions(a, name);
    for (let i = 0; i < named.size(); i++) {
        let fn = named.getOr(i, 0);
        if (a.names.functions.getOr(fn, "") != name) { continue; }
        let file = fileOf(t, fn);
        if (split > 0) {
            let qualifier = a.names.imports.getOr(toString(unit) + ":" + toString(file), "");
            if (qualifier != path[0:split]) { continue; }
        }
        if (file == unit) { return AstResult(id, ""); }
        if (privateDecl(a, fn) || !imported(a, unit, file)) { continue; }
        if (owner != 0 && owner != file) { return AstResult(0, "Ambiguous macro function: " + name); }
        owner = file;
    }
    if (owner == 0) { return AstResult(id, ""); }
    let fields = makeAstValues();
    fields.push(astText("name", name));
    return astMake(t, "Identifier", AstSpan(owner, 0, 0), fields);
}

@private func expand(s: MacroExpansion, id: Int, frame: Int, depth: Int, field: String) -> AstResult {
    let t = s.analysis.tree;
    let node = astNode(t, id);
    if (node.kind == "QuoteExpr") { return AstResult(id, ""); }
    if (frame != 0 && node.kind == "Identifier" && field != "member") {
        let current = s.frames.getOr(frame - 1, MacroFrame(0, 0, 0));
        let params = parameters(t, current.decl);
        for (let i = 0; i < params.size(); i++) {
            if (textOf(t, params.getOr(i, 0), "name") == textOf(t, id, "name")) {
                return expand(s, astGet(t, current.call, "arguments", i).child, current.parent, depth, field);
            }
        }
        if (field == "callee") { return templateCallee(s.analysis, id); }
    }
    if (frame != 0 && field == "callee" && node.kind == "MemberExpr" && callName(t, id) != "") {
        let bound = templateCallee(s.analysis, id);
        if (bound.id != id) { return bound; }
    }
    if (node.kind == "MacroCall") {
        let name = callName(t, childOf(t, id, "callee"));
        let decl = findMacro(s, node.span.file, name);
        if (decl < 0) { return AstResult(0, "Ambiguous macro: " + name); }
        if (decl == 0) { return AstResult(0, "Unknown macro: " + name); }
        if (depth >= 64 || s.frames.size() >= 10000) { return AstResult(0, "Macro expansion limit: " + name); }
        if (childOf(t, id, "body") != 0 || node.count != parameters(t, decl).size() + 1) {
            return AstResult(0, "Macro argument mismatch: " + name);
        }
        let body = childOf(t, decl, "body");
        if (astNode(t, body).count != 1) { return AstResult(0, "Expected single expression macro: " + name); }
        let stmt = childOf(t, body, "statements");
        let expr = 0;
        if (kindOf(t, stmt) == "ReturnStmt") { expr = childOf(t, stmt, "value"); }
        if (kindOf(t, stmt) == "ExprStmt") { expr = childOf(t, stmt, "expression"); }
        if (expr == 0) { return AstResult(0, "Expected macro result: " + name); }
        if (kindOf(t, expr) == "QuoteExpr") { expr = childOf(t, expr, "fragment"); }
        s.frames.push(MacroFrame(decl, id, frame));
        return expand(s, expr, s.frames.size(), depth + 1, "");
    }
    let changed = frame != 0;
    let fields = makeAstValues();
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (node.kind == "Program" && kindOf(t, bareDecl(t, item.child)) == "MacroDecl") { changed = true; continue; }
        if (item.child != 0) {
            let next = expand(s, item.child, frame, depth, item.field);
            if (next.error != "") { return next; }
            if (next.id != item.child) {
                changed = true;
                item = astChild(item.field, next.id);
            }
        }
        fields.push(item);
    }
    if (!changed) { return AstResult(id, ""); }
    return astRebuild(t, id, fields);
}

func expandMacros(a: Analysis, root: Int, macros: Symbols) -> AstResult {
    let t = a.tree;
    let node = astNode(t, root);
    for (let i = 0; i < node.count; i++) {
        let decl = bareDecl(t, astAt(t, root, i).child);
        if (kindOf(t, decl) != "MacroDecl") { continue; }
        let name = declName(t, decl);
        let params = parameters(t, decl);
        let seen = makeElementIds();
        for (let j = 0; j < params.size(); j++) {
            let p = textOf(t, params.getOr(j, 0), "name");
            if (seen.contains(p)) { return AstResult(0, "Duplicate macro parameter: " + p); }
            seen.put(p, j);
        }
        for (let j = 0; j < macros.size(); j++) {
            let other = macros.getOr(j, 0);
            if (fileOf(t, other) == node.span.file && declName(t, other) == name) {
                return AstResult(0, "Duplicate macro: " + name);
            }
        }
        macros.push(decl);
    }
    if (macros.size() == 0) { return AstResult(root, ""); }
    return expand(MacroExpansion(a, macros, makeMacroFrames()), root, 0, 0, "");
}
