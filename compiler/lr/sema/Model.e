import compiler.ast.Tree;
import compiler.package.Loader;
import compiler.source;
import std.strings;
import std.fs;

specialize TypeNames = std.Vector(String);
specialize Substitutions = std.Map(String, String);
specialize NodeTypes = std.Map(Int, String);
specialize Resolutions = std.Map(Int, Int);
specialize CheckedBodies = std.Set(String);

struct Declaration {
    let id: Int;
    let file: Int;
    let space: String;
    let name: String;
    let visibility: String;
}
specialize Declarations = std.Vector(Declaration);

// AST IDs are unique across the entire package graph. Types and references
// are stored separately so checking never mutates a parsed tree.
struct SemanticModel {
    let tree: AstTree;
    let files: SourceFiles;
    let graph: PackageGraph;
    let declarations: Declarations;
    let types: NodeTypes;
    let targets: Resolutions;
    let errors: TypeNames;
    let checked: CheckedBodies;
}

func semanticModel(files: SourceFiles, graph: PackageGraph) -> SemanticModel {
    return SemanticModel(astTree(), files, graph, makeDeclarations(), makeNodeTypes(),
                         makeResolutions(), makeTypeNames(), makeCheckedBodies());
}

struct Local {
    let id: Int;
    let name: String;
    let type: String;
    let initialized: Bool;
    let constant: Bool;
}
specialize Locals = std.Vector(Local);
struct Context {
    let model: SemanticModel;
    let file: Int;
    let space: String;
    let locals: Locals;
    let substitutions: Substitutions;
    let result: String;
    let policy: Bool;
    let depth: Int;
    let loops: Int;
}

func contextFor(m: SemanticModel, d: Declaration, vars: Substitutions, result: String, depth: Int) -> Context {
    let unit = unitFor(m, d.file);
    let policy = false;
    for (let i = 0; i < unit.imports.size(); i++) {
        let dep = unit.imports.getOr(i, Dependency("", "", ""));
        if (dep.name == "inference") { policy = true; }
    }
    return Context(m, d.file, d.space, makeLocals(), vars, result, policy, depth, 0);
}

func unitFor(m: SemanticModel, file: Int) -> PackageUnit {
    let none = PackageUnit("", 0, makeDependencies());
    for (let i = 0; i < m.graph.size(); i++) {
        let unit = m.graph.getOr(i, none);
        if (unit.fileId == file) { return unit; }
    }
    return none;
}

func sourceFor(m: SemanticModel, file: Int) -> SourceFile {
    return m.files.getOr(file - 1, SourceFile("", "", 0, makeLineStarts(), false));
}

func position(m: SemanticModel, id: Int) -> String {
    let n = astNode(m.tree, id);
    let file = sourceFor(m, n.span.file);
    let unit = unitFor(m, n.span.file);
    // An empty Modifier* can start at the preceding line's last byte.
    let start = n.span.begin;
    let bytes = view(file.text);
    while (start < n.span.end) {
        if (bytes.byteAt(start) <= 32) { start++; continue; }
        if (bytes.byteAt(start) == 47 && bytes.byteAt(start + 1) == 47) {
            while (start < n.span.end && bytes.byteAt(start) != 10) { start++; }
            continue;
        }
        break;
    }
    let pos = locate(file, start);
    return unit.name + ":" + toString(pos.line) + ":" + toString(pos.column);
}

func report(m: SemanticModel, id: Int, message: String) -> String {
    if (m.errors.size() == 0) { m.errors.push(position(m, id) + ": " + message); }
    return "";
}

func child(m: SemanticModel, id: Int, key: String, i: Int = 0) -> Int {
    let v = astGet(m.tree, id, key, i);
    return v.child;
}

func scalar(m: SemanticModel, id: Int, key: String) -> String {
    let v = astGet(m.tree, id, key);
    return v.text;
}

func kindOf(m: SemanticModel, id: Int) -> String {
    let n = astNode(m.tree, id);
    return n.kind;
}

func declName(m: SemanticModel, id: Int) -> String {
    return scalar(m, child(m, id, "name"), "name");
}

func qualified(space: String, name: String) -> String {
    if (space == "") { return name; }
    return space + "." + name;
}

func spelling(m: SemanticModel, id: Int) -> String {
    let kind = kindOf(m, id);
    if (kind == "Identifier") { return scalar(m, id, "name"); }
    if (kind != "MemberExpr") { return ""; }
    let base = spelling(m, child(m, id, "object"));
    if (base == "") { return ""; }
    return qualified(base, scalar(m, child(m, id, "member"), "name"));
}

func declAt(list: Declarations, i: Int) -> Declaration {
    return list.getOr(i, Declaration(0, 0, "", "", ""));
}

func localAt(list: Locals, i: Int) -> Local {
    return list.getOr(i, Local(0, "", "", false, false));
}

func localIndex(c: Context, name: String) -> Int {
    for (let i = c.locals.size() - 1; i >= 0; i--) {
        let v = localAt(c.locals, i);
        if (v.name == name) { return i; }
    }
    return -1;
}

func collectDecls(m: SemanticModel, root: Int, file: Int, space: String, inherited: String) -> Void {
    let node = astNode(m.tree, root);
    for (let i = 0; i < node.count; i++) {
        let value = astAt(m.tree, root, i);
        let id = value.child;
        let visibility = inherited;
        if (kindOf(m, id) == "VisibleDecl") {
            let modifier = scalar(m, child(m, id, "modifier"), "name");
            if (modifier == "private" || modifier == "internal") { visibility = modifier; }
            id = child(m, id, "declaration");
        }
        let kind = kindOf(m, id);
        if (kind == "ImportDecl") { continue; }
        if (kind == "FunctionDecl") {
            for (let j = 0; child(m, id, "modifiers", j) != 0; j++) {
                let modifier = scalar(m, child(m, id, "modifiers", j), "name");
                if (modifier == "private" || modifier == "internal") { visibility = modifier; }
            }
        }
        let name = declName(m, id);
        if (name == "") { report(m, id, "Unsupported file declaration: " + kind); return; }
        let d = Declaration(id, file, space, name, visibility);
        m.declarations.push(d);
        if (kind == "NamespaceDecl") {
            collectDecls(m, child(m, id, "body"), file, qualified(space, name), visibility);
        }
    }
}

// Only direct imports participate in lookup. Strip a package qualifier
// only for declarations reached through that particular import edge.
@private func lookupAt(c: Context, name: String) -> Declarations {
    let m = c.model;
    let unit = unitFor(m, c.file);
    let local = makeDeclarations();
    let imported = makeDeclarations();
    for (let i = 0; i < m.declarations.size(); i++) {
        let d = declAt(m.declarations, i);
        let key = qualified(d.space, d.name);
        if (d.file == c.file) {
            if (name == key && (d.visibility != "private" || d.space == "" || d.space == c.space ||
                startsWith(c.space, d.space + "."))) { local.push(d); }
            continue;
        }
        if (d.visibility == "private" || (name != key && !endsWith(name, "." + key))) { continue; }
        let source = unitFor(m, d.file);
        if (d.visibility == "internal" && parentPath(unit.name) != parentPath(source.name)) { continue; }
        for (let j = 0; j < unit.imports.size(); j++) {
            let dep = unit.imports.getOr(j, Dependency("", "", ""));
            if (dep.unit == source.name && (name == key || name == qualified(dep.name, key))) {
                imported.push(d);
                break;
            }
        }
    }
    if (local.size() > 0) { return local; }
    return imported;
}

func lookupName(c: Context, name: String) -> Declarations {
    let prefix = c.space;
    while (prefix != "") {
        let found = lookupAt(c, qualified(prefix, name));
        if (found.size() > 0) { return found; }
        let s = view(prefix);
        let end = s.size() - 1;
        while (end > 0 && s.byteAt(end) != 46) { end--; }
        prefix = s.subview(0, end).toString();
    }
    return lookupAt(c, name);
}
