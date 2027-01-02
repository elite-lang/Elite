import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.package.Templates;
import compiler.package.Sources;
import compiler.parser.implode;
import compiler.parser.sglr;
import compiler.source;
import compiler.translater.declarations.Scope;
import compiler.typesystem.types.Types;
import compiler.typesystem.inference.Shapes;
import std.strings;

specialize TemplateDecls = std.Map(String, Int);
specialize TemplateTypes = std.Map(String, Int);
specialize TemplateNames = std.Map(String, String);
specialize ActiveTemplates = std.Set(String);
specialize EmittedDecls = std.SharedVector(Int);
specialize EnclosingStack = std.SharedVector(TemplateTypes);

struct ExpandState {
    let analysis: Analysis;
    let grammar: LR;
    let bindings: Bindings;
    let files: SourceFiles;
    let templates: TemplateDecls;
    let anonymous: TemplateNames;
    let factories: ActiveTemplates;
    let active: ActiveTemplates;
    let needed: SourceNames;
    let emitted: EmittedDecls;
    let errors: SourceNames;
    let serials: Symbols;
    let enclosing: EnclosingStack;
}

@private func currentEnclosing(state: ExpandState) -> TemplateTypes {
    if (state.enclosing.size() == 0) { return makeTemplateTypes(); }
    return state.enclosing.getOr(state.enclosing.size() - 1, makeTemplateTypes());
}

@private func errorOf(state: ExpandState) -> String {
    if (state.errors.size() == 0) { return ""; }
    return state.errors.getOr(0, "");
}

@private func fail(state: ExpandState, message: String) -> Int {
    if (state.errors.size() == 0) { state.errors.push(message); }
    return 0;
}

@private func nextSerial(state: ExpandState) -> Int {
    let n = state.serials.size();
    state.serials.push(0);
    return n;
}

@private func renameKey(key: String, instance: String) -> String {
    if (endsWith(key, "Self")) { return key[0:len(key) - 4] + instance; }
    if (startsWith(key, "shared__")) { return "$" + key[8:len(key)]; }
    let pos = find(view(key), "__");
    if (pos >= 0) { return key[0:pos] + instance + "$" + key[pos + 2:len(key)]; }
    return key;
}

@private func cloneTree(state: ExpandState, id: Int, span: AstSpan, types: TemplateTypes, instance: String) -> Int {
    let t = state.analysis.tree;
    if (id == 0) { return 0; }
    let node = astNode(t, id);
    if (node.kind == "NamedType") {
        let name = textOf(t, id, "name");
        if (types.contains(name)) { return cloneTree(state, types.getOr(name, 0), span, makeTemplateTypes(), ""); }
    }
    let fields = makeAstValues();
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.tag == "Child") {
            let child = cloneTree(state, item.child, span, types, instance);
            if (child == 0 && item.child != 0) { return 0; }
            item = astChild(item.field, child);
        } else if (item.tag == "Text" && item.field == "name" && instance != "") {
            item = astText(item.field, renameKey(item.text, instance));
        }
        if (!fields.push(item)) { fail(state, "Cannot instantiate template"); return 0; }
    }
    let made = astMake(t, node.kind, span, fields);
    if (made.error != "") { fail(state, made.error); return 0; }
    return made.id;
}

@private func pathOf(t: AstTree, id: Int) -> String {
    if (kindOf(t, id) == "Identifier") { return textOf(t, id, "name"); }
    if (kindOf(t, id) != "MemberExpr") { return ""; }
    let prefix = pathOf(t, childOf(t, id, "object"));
    if (prefix == "") { return ""; }
    return prefix + "." + textOf(t, childOf(t, id, "member"), "name");
}

@private func knownTemplate(state: ExpandState, path: String) -> Bool {
    if (startsWith(path, "std.")) { return knownStandardTemplate(path[4:len(path)]); }
    return state.templates.contains(path);
}

@private func parseTemplate(state: ExpandState, path: String, source: String) -> Int {
    let file = indexSource(path, source);
    let fileId = addSource(state.files, file);
    if (fileId == 0) { return fail(state, "Cannot register template: " + path); }
    let parsed = parseScoped(state.grammar, file.text, 0, makeSyntaxScopes());
    if (parsed.roots.size() == 0) { return fail(state, path + ": unexpected input"); }
    let result = implode(state.analysis.tree, parsed, file.text, fileId, state.bindings);
    if (result.error != "") { return fail(state, path + ": " + result.error); }
    let program = astNode(state.analysis.tree, result.id);
    if (program.count != 1 || kindOf(state.analysis.tree, astAt(state.analysis.tree, result.id, 0).child) != "TemplateDecl") {
        return fail(state, path + " requires one template declaration");
    }
    let decl = astAt(state.analysis.tree, result.id, 0).child;
    state.analysis.templates.put(path, decl);
    return decl;
}

@private func lookupTemplate(state: ExpandState, path: String) -> Int {
    if (state.templates.contains(path)) { return state.templates.getOr(path, 0); }
    if (state.analysis.templates.contains(path)) { return state.analysis.templates.getOr(path, 0); }
    if (!startsWith(path, "std.") || !knownStandardTemplate(path[4:len(path)])) {
        return fail(state, path + " is not a standard template");
    }
    return parseTemplate(state, path, standardTemplate(path[4:len(path)]));
}

@private func noteImport(state: ExpandState, path: String) -> Void {
    for (let i = 0; i < state.needed.size(); i++) {
        if (state.needed.getOr(i, "") == path) { return; }
    }
    state.needed.push(path);
}

@private func providerOf(path: String) -> String {
    if (path == "std.HashMap" || path == "std.HashSet") { return "std.hash"; }
    if (path == "std.Arena") { return "std.memory"; }
    return "";
}

@private func application(state: ExpandState, app: Int, span: AstSpan) -> String {
    let t = state.analysis.tree;
    let path = textOf(t, app, "name");
    let args = makeSymbols();
    let node = astNode(t, app);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, app, i);
        if (item.field != "arguments") { continue; }
        let rewritten = rewriteNode(state, item.child);
        if (rewritten == 0) { return ""; }
        args.push(rewritten);
    }
    // Anonymous declarations are local to a file. Only standard templates
    // with primitive arguments have a file-independent identity here.
    let shared = startsWith(path, "std.");
    let key = path + "(";
    for (let i = 0; i < args.size(); i++) {
        if (i > 0) { key = key + ","; }
        let ty = typeSyntax(t, args.getOr(i, 0));
        if (!scalarType(ty)) { shared = false; }
        key = key + ty;
    }
    key = key + ")";
    if (state.anonymous.contains(key)) { return state.anonymous.getOr(key, ""); }
    let name = "$template" + toString(fileOf(t, app)) + "_" + toString(nextSerial(state));
    state.anonymous.put(key, name);
    if (shared) { state.analysis.names.imports.put("template:" + name, key); }
    if (!expandInto(state, path, name, args, span)) { return ""; }
    return name;
}

@private func typeArgument(state: ExpandState, id: Int) -> Int {
    let t = state.analysis.tree;
    let kind = kindOf(t, id);
    if (kind == "IntLiteral") {
        let fields = makeAstValues();
        fields.push(astText("name", toString(Int(astGet(t, id, "value").number))));
        let made = astMake(t, "NamedType", astNode(t, id).span, fields);
        if (made.error != "") { fail(state, made.error); return 0; }
        return made.id;
    }
    if (kind == "CallExpr") {
        let fields = makeAstValues();
        fields.push(astText("name", pathOf(t, childOf(t, id, "callee"))));
        let node = astNode(t, id);
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.field != "arguments") { continue; }
            let arg = typeArgument(state, item.child);
            if (arg == 0) { return 0; }
            fields.push(astChild("arguments", arg));
        }
        let made = astMake(t, "ApplyType", astNode(t, id).span, fields);
        if (made.error != "") { fail(state, made.error); return 0; }
        return made.id;
    }
    let path = pathOf(t, id);
    if (path == "") { fail(state, "Expected template type argument"); return 0; }
    let enclosing = currentEnclosing(state);
    if (enclosing.contains(path)) {
        return cloneTree(state, enclosing.getOr(path, 0), astNode(t, id).span, makeTemplateTypes(), "");
    }
    let fields = makeAstValues();
    fields.push(astText("name", path));
    let made = astMake(t, "NamedType", astNode(t, id).span, fields);
    if (made.error != "") { fail(state, made.error); return 0; }
    return made.id;
}

@private func rewriteNode(state: ExpandState, id: Int) -> Int {
    let t = state.analysis.tree;
    if (id == 0 || errorOf(state) != "") { return id; }
    let node = astNode(t, id);
    if (node.kind == "ApplyType" && knownTemplate(state, textOf(t, id, "name"))) {
        let name = application(state, id, node.span);
        if (name == "") { return 0; }
        let fields = makeAstValues();
        fields.push(astText("name", name));
        let made = astMake(t, "NamedType", node.span, fields);
        if (made.error != "") { fail(state, made.error); return 0; }
        return made.id;
    }
    if (node.kind == "CallExpr") {
        let callee = childOf(t, id, "callee");
        if (kindOf(t, callee) == "CallExpr") {
            let family = pathOf(t, childOf(t, callee, "callee"));
            if (knownTemplate(state, family)) {
                let app = typeArgument(state, callee);
                if (app == 0) { return 0; }
                let name = application(state, app, node.span);
                if (name == "") { return 0; }
                let factory = name;
                if (state.factories.contains(name)) { factory = "make" + name; }
                let identFields = makeAstValues();
                identFields.push(astText("name", factory));
                let ident = astMake(t, "Identifier", astNode(t, callee).span, identFields);
                if (ident.error != "") { fail(state, ident.error); return 0; }
                let fields = makeAstValues();
                fields.push(astChild("callee", ident.id));
                for (let i = 0; i < node.count; i++) {
                    let item = astAt(t, id, i);
                    if (item.field != "arguments") { continue; }
                    let arg = rewriteNode(state, item.child);
                    if (arg == 0 && item.child != 0) { return 0; }
                    fields.push(astChild("arguments", arg));
                }
                let made = astMake(t, "CallExpr", node.span, fields);
                if (made.error != "") { fail(state, made.error); return 0; }
                return made.id;
            }
        }
    }
    let fields = makeAstValues();
    let changed = false;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.tag == "Child") {
            let child = rewriteNode(state, item.child);
            if (errorOf(state) != "") { return 0; }
            if (child != item.child) {
                item = astChild(item.field, child);
                changed = true;
            }
        }
        if (!fields.push(item)) { fail(state, "Cannot rewrite template syntax"); return 0; }
    }
    if (!changed) { return id; }
    let made = astMake(t, node.kind, node.span, fields);
    if (made.error != "") { fail(state, made.error); return 0; }
    return made.id;
}

@private func collectEmit(state: ExpandState, id: Int) -> Bool {
    let t = state.analysis.tree;
    let kind = kindOf(t, id);
    if (kind == "StdSpecialization" || kind == "RecordSpecialization") {
        let path = textOf(t, childOf(t, id, "family"), "name");
        if (kind == "StdSpecialization" && !startsWith(path, "std.")) { path = "std." + path; }
        if (knownTemplate(state, path)) {
            let args = makeSymbols();
            let node = astNode(t, id);
            for (let i = 0; i < node.count; i++) {
                let item = astAt(t, id, i);
                if (item.field != "arguments") { continue; }
                let rewritten = rewriteNode(state, item.child);
                if (rewritten == 0) { return false; }
                args.push(rewritten);
            }
            return expandInto(state, path, declName(t, id), args, astNode(t, id).span);
        }
    }
    if (kind == "TemplateDecl") { return true; }
    let rewritten = rewriteNode(state, id);
    if (rewritten == 0 && errorOf(state) != "") { return false; }
    return state.emitted.push(rewritten);
}

@private func expandInto(state: ExpandState, path: String, name: String, args: Symbols, span: AstSpan) -> Bool {
    let decl = lookupTemplate(state, path);
    if (decl == 0) { return false; }
    let t = state.analysis.tree;
    let params = parameters(t, decl);
    if (params.size() != args.size()) { fail(state, path + " has wrong type argument count"); return false; }
    if (state.active.contains(path)) { fail(state, path + " has a cyclic template dependency"); return false; }
    state.active.add(path);
    let types = makeTemplateTypes();
    for (let i = 0; i < args.size(); i++) {
        types.put(declName(t, params.getOr(i, 0)), args.getOr(i, 0));
    }
    state.enclosing.push(types);
    let provider = providerOf(path);
    if (provider != "") { noteImport(state, provider); }
    let body = childOf(t, decl, "body");
    let node = astNode(t, body);
    for (let i = 0; i < node.count; i++) {
        let cloned = cloneTree(state, astAt(t, body, i).child, span, types, name);
        if (cloned == 0) { state.enclosing.pop(); state.active.erase(path); return false; }
        if (kindOf(t, cloned) == "ImportDecl") { noteImport(state, textOf(t, cloned, "path")); }
        if (kindOf(t, cloned) == "FunctionDecl" && declName(t, cloned) == "make" + name) {
            state.factories.add(name);
        }
        if (!collectEmit(state, cloned)) { state.enclosing.pop(); state.active.erase(path); return false; }
    }
    state.enclosing.pop();
    state.active.erase(path);
    return true;
}

func expandTemplates(a: Analysis, grammar: LR, bindings: Bindings, files: SourceFiles, root: Int, needed: SourceNames) -> AstResult {
    let state = ExpandState(a, grammar, bindings, files, makeTemplateDecls(), makeTemplateNames(),
                            makeActiveTemplates(), makeActiveTemplates(), needed, makeEmittedDecls(),
                            makeSourceNames(), makeSymbols(), makeEnclosingStack());
    let t = a.tree;
    let node = astNode(t, root);
    for (let i = 0; i < node.count; i++) {
        let stmt = bareDecl(t, astAt(t, root, i).child);
        if (kindOf(t, stmt) == "TemplateDecl") { state.templates.put(declName(t, stmt), stmt); }
    }
    for (let i = 0; i < node.count; i++) {
        if (!collectEmit(state, astAt(t, root, i).child)) { return AstResult(0, errorOf(state)); }
    }
    let fields = makeAstValues();
    for (let i = 0; i < state.emitted.size(); i++) {
        if (!fields.push(astChild("statements", state.emitted.getOr(i, 0)))) {
            return AstResult(0, "Cannot rebuild specialized program");
        }
    }
    return astMake(t, "Program", astNode(t, root).span, fields);
}
