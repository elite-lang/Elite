import compiler.parser.sglr;
import compiler.parser.implode;
import compiler.ast;
import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.typesystem.inference.Shapes;
import compiler.package.Loader;
import library.compiler.loader;
import compiler.source;
import std.fs;
import std.strings;

specialize RenameMap = std.Map(String, String);
specialize TemplateCache = std.Map(String, Int);

@private func endsWithSelf(name: String) -> Bool {
    return len(name) >= 4 && name[len(name) - 4:len(name)] == "Self";
}

@private func renameName(name: String, instance: String, types: RenameMap) -> String {
    if (types.contains(name)) { return types.getOr(name, name); }
    if (name == "Self") { return instance; }
    if (endsWithSelf(name)) { return name[0:len(name) - 4] + instance; }
    if (startsWith(name, "shared__")) { return "$" + name[8:len(name)]; }
    let cut = view(name).find("__");
    if (cut >= 0) { return name[0:cut] + instance + "$" + name[cut + 2:len(name)]; }
    return name;
}

@private func cloneRenamed(t: AstTree, id: Int, instance: String, types: RenameMap, unit: Int) -> AstResult {
    let node = astNode(t, id);
    let fields = makeAstValues();
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.tag == "Child") {
            let child = cloneRenamed(t, item.child, instance, types, unit);
            if (child.error != "") { return child; }
            item = astChild(item.field, child.id);
        } else if (item.tag == "Text" && (item.field == "name" || node.kind == "NamedType" || node.kind == "Identifier" || node.kind == "TemplateName")) {
            item = astText(item.field, renameName(item.text, instance, types));
        }
        fields.push(item);
    }
    return astMake(t, node.kind, AstSpan(unit, 0, 0), fields);
}

@private func typeArgName(t: AstTree, id: Int) -> String {
    return typeSyntax(t, id);
}

@private func familyLeaf(path: String) -> String {
    let cut = 0;
    for (let i = 0; i < len(path); i++) {
        if (path[i:i + 1] == ".") { cut = i + 1; }
    }
    return path[cut:len(path)];
}

@private func templateRoot(entry: String) -> String {
    let root = projectRoot(entry);
    let templates = joinPath(joinPath(joinPath(root, "library"), "std"), "templates");
    if (isDirectory(templates)) { return root; }
    let here = currentDir();
    if (here.ok) {
        let alt = projectRoot(here.path);
        if (isDirectory(joinPath(joinPath(joinPath(alt, "library"), "std"), "templates"))) { return alt; }
        if (isDirectory(joinPath(joinPath(joinPath(here.path, "library"), "std"), "templates"))) { return here.path; }
    }
    return root;
}

@private func loadTemplate(a: Analysis, files: SourceFiles, grammar: LR, bindings: Bindings, cache: TemplateCache, root: String, family: String) -> AstResult {
    if (cache.contains(family)) { return AstResult(cache.getOr(family, 0), ""); }
    let leaf = familyLeaf(family);
    let path = joinPath(joinPath(joinPath(root, "library"), "std"), joinPath("templates", leaf + ".e"));
    if (!startsWith(family, "std.") || !isFile(path)) {
        return AstResult(0, "Unknown record template: " + family);
    }
    let file = loadSource(path);
    if (!file.ok) { return AstResult(0, "cannot read template: " + path); }
    let fileId = addSource(files, file);
    if (fileId == 0) { return AstResult(0, "too many sources"); }
    let parsed = parseScoped(grammar, file.text, 0, makeSyntaxScopes());
    if (parsed.roots.size() == 0) { return AstResult(0, path + ": unexpected input"); }
    let result = implode(a.tree, parsed, file.text, fileId, bindings);
    if (result.error != "") { return AstResult(0, path + ": " + result.error); }
    let program = astNode(a.tree, result.id);
    if (program.count != 1 || kindOf(a.tree, astAt(a.tree, result.id, 0).child) != "TemplateDecl") {
        return AstResult(0, path + ": expected one template declaration");
    }
    let decl = astAt(a.tree, result.id, 0).child;
    if (declName(a.tree, decl) != leaf) { return AstResult(0, path + ": mismatched template name"); }
    cache.put(family, decl);
    return AstResult(decl, "");
}

@private func instantiate(a: Analysis, files: SourceFiles, grammar: LR, bindings: Bindings, cache: TemplateCache,
                          root: String, family: String, name: String, args: TypeParts, unit: Int) -> AstResult {
    let loaded = loadTemplate(a, files, grammar, bindings, cache, root, family);
    if (loaded.error != "") { return loaded; }
    let decl = loaded.id;
    let t = a.tree;
    let params = astNode(t, decl);
    let types = makeRenameMap();
    let n = 0;
    for (let i = 0; i < params.count; i++) {
        let item = astAt(t, decl, i);
        if (item.field != "parameters") { continue; }
        if (n >= args.size()) { return AstResult(0, "Wrong type argument count: " + family); }
        types.put(textOf(t, item.child, "name"), args.getOr(n, ""));
        n++;
    }
    if (n != args.size()) { return AstResult(0, "Wrong type argument count: " + family); }
    let body = childOf(t, decl, "body");
    let block = astNode(t, body);
    let fields = makeAstValues();
    for (let i = 0; i < block.count; i++) {
        let stmt = astAt(t, body, i).child;
        if (kindOf(t, stmt) == "ImportDecl") { continue; }
        if (kindOf(t, stmt) == "RecordSpecialization") {
            let nestedFamily = textOf(t, childOf(t, stmt, "family"), "name");
            let nestedLeaf = familyLeaf(nestedFamily);
            let nestedPath = joinPath(joinPath(joinPath(root, "library"), "std"), joinPath("templates", nestedLeaf + ".e"));
            if (!isFile(nestedPath)) {
                let cloned = cloneRenamed(t, stmt, name, types, unit);
                if (cloned.error != "") { return cloned; }
                fields.push(astChild("statements", cloned.id));
                continue;
            }
            if (!startsWith(nestedFamily, "std.")) { nestedFamily = "std." + nestedFamily; }
            let nestedArgs = makeTypeParts();
            let spec = astNode(t, stmt);
            for (let j = 0; j < spec.count; j++) {
                let arg = astAt(t, stmt, j);
                if (arg.field != "arguments") { continue; }
                nestedArgs.push(renameName(typeArgName(t, arg.child), name, types));
            }
            let nestedName = renameName(declName(t, stmt), name, types);
            let nested = instantiate(a, files, grammar, bindings, cache, root, nestedFamily, nestedName, nestedArgs, unit);
            if (nested.error != "") { return nested; }
            let nestedBlock = astNode(t, nested.id);
            for (let j = 0; j < nestedBlock.count; j++) {
                fields.push(astChild("statements", astAt(t, nested.id, j).child));
            }
            continue;
        }
        let cloned = cloneRenamed(t, stmt, name, types, unit);
        if (cloned.error != "") { return cloned; }
        fields.push(astChild("statements", cloned.id));
    }
    return astMake(t, "Block", AstSpan(unit, 0, 0), fields);
}

func expandTemplates(a: Analysis, rootId: Int, files: SourceFiles, grammar: LR, bindings: Bindings, entry: String) -> AstResult {
    let t = a.tree;
    let program = astNode(t, rootId);
    let cache = makeTemplateCache();
    let root = templateRoot(entry);
    let fields = makeAstValues();
    let changed = false;
    let unit = astNode(t, rootId).span.file;
    let locals = makeRenameMap();
    for (let i = 0; i < program.count; i++) {
        let decl = astAt(t, rootId, i).child;
        if (kindOf(t, decl) == "GenericStructDecl") { locals.put(declName(t, decl), declName(t, decl)); }
    }
    for (let i = 0; i < program.count; i++) {
        let item = astAt(t, rootId, i);
        let id = item.child;
        if (kindOf(t, id) != "RecordSpecialization") {
            fields.push(item);
            continue;
        }
        let family = textOf(t, childOf(t, id, "family"), "name");
        if (!startsWith(family, "std.") && familyLeaf(family) == family) {
            // A local generic record wins over a standard template of the same name.
            if (locals.contains(family) ||
                !isFile(joinPath(joinPath(joinPath(root, "library"), "std"), joinPath("templates", family + ".e")))) {
                fields.push(item);
                continue;
            }
            family = "std." + family;
        }
        if (!startsWith(family, "std.")) {
            fields.push(item);
            continue;
        }
        let args = makeTypeParts();
        let spec = astNode(t, id);
        for (let j = 0; j < spec.count; j++) {
            let arg = astAt(t, id, j);
            if (arg.field == "arguments") { args.push(typeArgName(t, arg.child)); }
        }
        let generated = instantiate(a, files, grammar, bindings, cache, root, family, declName(t, id), args, unit);
        if (generated.error != "") { return generated; }
        let block = astNode(t, generated.id);
        for (let j = 0; j < block.count; j++) {
            fields.push(astChild("statements", astAt(t, generated.id, j).child));
        }
        changed = true;
    }
    if (!changed) { return AstResult(rootId, ""); }
    return astRebuild(t, rootId, fields);
}
