import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.typesystem.inference.Shapes;
import std.fs;
import std.strings;

// Qualified source names are mapped to file-local symbols. Only the names
// exported by a directly imported file enter an importing scope.
struct SpaceName { let file: Int; let path: String; let target: String; let internal: Bool; }
specialize SpaceNames = std.SharedVector(SpaceName);
struct Space {
    let a: Analysis;
    let unit: Int;
    let exports: SpaceNames;
    let names: TypeArgs;
}

@private func scopeCopy(s: Space) -> Space {
    return Space(s.a, s.unit, s.exports, s.names.clone());
}

@private func importSpace(s: Space, path: String) -> Bool {
    let files = s.a.names.files;
    let found = false;
    for (let i = 0; i < s.exports.size(); i++) {
        let item = s.exports.getOr(i, SpaceName(0, "", "", false));
        let key = toString(s.unit) + ":" + toString(item.file);
        if (s.a.names.imports.getOr(key, s.a.names.imports.getOr("$block:" + key, "")) != path) { continue; }
        if (item.internal && parentPath(files.getOr(item.file, "")) != parentPath(files.getOr(s.unit, ""))) { continue; }
        found = true;
        s.names.put(path + "." + item.path, item.target);
        let prev = s.names.getOr(item.path, item.target);
        if (prev != item.target) { s.names.put(item.path, ""); }
        else { s.names.put(item.path, item.target); }
    }
    return found;
}

@private func unwrap(t: AstTree, id: Int) -> Int {
    if (kindOf(t, id) == "VisibleDecl") { return childOf(t, id, "declaration"); }
    return id;
}

@private func modifier(t: AstTree, id: Int, name: String) -> Bool {
    if (kindOf(t, id) == "VisibleDecl") { return textOf(t, childOf(t, id, "modifier"), "name") == name; }
    return hasModifier(t, id, name);
}

// Collect names before rewriting bodies, including reopened namespaces.
@private func collect(s: Space, block: Int, prefix: String, hidden: Bool, anonymous: Bool, internal: Bool, defaultName: String) -> Void {
    let t = s.a.tree;
    let body = astNode(t, block);
    for (let i = 0; i < body.count; i++) {
        let raw = astAt(t, block, i).child;
        let id = unwrap(t, raw);
        let name = declName(t, id);
        let local = hidden || modifier(t, raw, "private") || (anonymous && !modifier(t, raw, "public"));
        let restricted = internal || modifier(t, raw, "internal");
        if (kindOf(t, id) == "NamespaceDecl") {
            let instance = startsWith(name, "$instance$");
            if (instance) { name = name[10:len(name)]; }
            let path = prefix;
            if (name != "") { path = prefix + name + "."; }
            let entry = "";
            if (instance) { entry = name; }
            collect(s, childOf(t, id, "body"), path, local, name == "", restricted, entry);
        } else if (name != "" && (prefix != "" || anonymous)) {
            let path = prefix + name;
            let target = "$ns" + toString(s.unit) + "$" + path;
            if (anonymous && !local) { target = name; }
            s.names.put(path, target);
            if (!local) { s.exports.push(SpaceName(s.unit, path, target, restricted)); }
            if (prefix != "" && modifier(t, raw, "private")) { s.names.put("$owner$" + target, prefix); }
            if (name == defaultName) {
                s.names.put(name, target);
                if (!local) { s.exports.push(SpaceName(s.unit, name, target, restricted)); }
            }
        }
    }
}

@private func lookup(s: Space, prefix: String, name: String) -> String {
    let scope = prefix;
    while (scope != "") {
        if (s.names.contains(scope + name)) { return s.names.getOr(scope + name, ""); }
        let i = len(scope) - 2;
        while (i >= 0 && view(scope).byteAt(i) != 46) { i--; }
        scope = scope[0:i+1];
    }
    return s.names.getOr(name, "");
}

@private func renamed(t: AstTree, id: Int, name: String) -> AstResult {
    let fields = makeAstValues();
    fields.push(astText("name", name));
    if (kindOf(t, id) == "MemberExpr") { return astMake(t, "Identifier", astNode(t, id).span, fields); }
    return astRebuild(t, id, fields);
}

@private func rewrite(s: Space, id: Int, prefix: String, label: String, declaration: String) -> AstResult {
    let t = s.a.tree;
    let node = astNode(t, id);
    if (node.kind == "QuoteExpr") { return AstResult(id, ""); }
    if (node.kind == "Identifier" && (label == "member" || label == "modifiers" || label == "name")) {
        if (label == "name" && declaration != "") { return renamed(t, id, declaration); }
        return AstResult(id, "");
    }
    if (node.kind == "MemberExpr" || node.kind == "Identifier" || node.kind == "NamedType") {
        let path = callName(t, id);
        if (node.kind == "NamedType") { path = textOf(t, id, "name"); }
        if (path != "" && !startsWith(path, ".")) {
            let target = lookup(s, prefix, path);
            if (target != "") {
                let owner = s.names.getOr("$owner$" + target, "");
                if (owner != "" && !startsWith(prefix, owner)) { return AstResult(0, "Private declaration: " + path); }
                return renamed(t, id, target);
            }
        }
    }
    let fields = makeAstValues();
    if (node.kind == "Block") {
        let err = statements(scopeCopy(s), id, prefix, fields, false, false);
        if (err != "") { return AstResult(0, err); }
        return astRebuild(t, id, fields);
    }
    let nested = s;
    if (node.kind == "FunctionDecl" || node.kind == "LambdaExpr" || node.kind == "MacroDecl") {
        nested = scopeCopy(s);
        let params = parameters(t, id);
        for (let i = 0; i < params.size(); i++) {
            let p = params.getOr(i, 0);
            let name = declName(t, p);
            if (node.kind == "MacroDecl") { name = textOf(t, p, "name"); }
            nested.names.put(prefix + name, name);
        }
    }
    let changed = false;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.child != 0) {
            let alias = "";
            if (item.field == "name") { alias = declaration; }
            let next = rewrite(nested, item.child, prefix, item.field, alias);
            if (next.error != "") { return next; }
            if (next.id != item.child) {
                item = astChild(item.field, next.id);
                changed = true;
            }
        }
        fields.push(item);
    }
    if (!changed) { return AstResult(id, ""); }
    // A lexical rename does not turn an ordinary source lambda into an
    // expanded syntax lambda. Preserve its original lowering convention.
    if (node.kind == "LambdaExpr" && node.previous == 0) {
        return astMake(t, node.kind, node.span, fields);
    }
    return astRebuild(t, id, fields);
}

@private func statements(s: Space, block: Int, prefix: String, out: AstValues, global: Bool, anonymous: Bool) -> String {
    let t = s.a.tree;
    let body = astNode(t, block);
    for (let i = 0; i < body.count; i++) {
        let raw = astAt(t, block, i).child;
        let id = unwrap(t, raw);
        let kind = kindOf(t, id);
        let name = declName(t, id);
        if (kind == "NamespaceDecl") {
            let instance = startsWith(name, "$instance$");
            if (instance) { name = name[10:len(name)]; }
            let path = prefix;
            if (name != "") { path = prefix + name + "."; }
            let err = statements(scopeCopy(s), childOf(t, id, "body"), path, out, global, name == "");
            if (err != "") { return err; }
            continue;
        }
        if (kind == "ImportDecl" && !global && importSpace(s, textOf(t, id, "path"))) { continue; }
        let target = "";
        if (global && (prefix != "" || anonymous) && name != "") { target = lookup(s, prefix, name); }
        if (!global && anonymous && name != "" && !modifier(t, raw, "public")) {
            target = "$local" + toString(block) + "$" + name;
        }
        let result = rewrite(s, id, prefix, "statements", target);
        if (result.error != "") { return result.error; }
        if (!global && (kind == "VarDecl" || kind == "ConstDecl")) {
            if (target == "") { target = name; }
            s.names.put(prefix + name, target);
        }
        let emitted = result.id;
        if (global && kindOf(t, raw) == "VisibleDecl") {
            let fields = makeAstValues();
            fields.push(astAt(t, raw, 0));
            fields.push(astChild("declaration", result.id));
            let wrapped = astMake(t, "VisibleDecl", astNode(t, raw).span, fields);
            if (wrapped.error != "") { return wrapped.error; }
            emitted = wrapped.id;
        }
        out.push(astChild("statements", emitted));
    }
    return "";
}

func expandNamespaces(a: Analysis, root: Int, exports: SpaceNames, first: Int) -> AstResult {
    let t = a.tree;
    let program = astNode(t, root);
    let s = Space(a, program.span.file, exports, makeTypeArgs());
    let active = false;
    for (let i = root; i >= first; i--) {
        if (kindOf(t, i) == "NamespaceDecl" || (exports.size() > 0 && kindOf(t, i) == "ImportDecl")) { active = true; break; }
    }
    for (let i = 0; i < program.count; i++) {
        let id = astAt(t, root, i).child;
        if (kindOf(t, id) == "ImportDecl" && importSpace(s, textOf(t, id, "path"))) { active = true; }
    }
    if (!active) { return AstResult(root, ""); }
    collect(s, root, "", false, false, false, "");
    let fields = makeAstValues();
    let err = statements(s, root, "", fields, true, false);
    if (err != "") { return AstResult(0, err); }
    return astRebuild(t, root, fields);
}
