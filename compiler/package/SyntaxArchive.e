import compiler.typesystem.inference.Shapes;
import compiler.package.Imports;
import compiler.source;
import compiler.ast.Tree;
import compiler.elp.Package;
import compiler.elp.AstCodec;
import library.compiler.loader;
import std.fs;
import std.strings;

// Decode in isolation, then rebase child IDs into the consumer's tree.
// Wire ranges describe the unavailable provider source, not the caller.
@private func importProgram(tree: AstTree, image: ElpTree, owner: Int) -> AstResult {
    if (image.error != "") { return AstResult(0, image.error); }
    if (astNode(image.tree, image.root).kind != "Program") { return AstResult(0, "expected ELP program"); }
    let offset = tree.nodes.size();
    for (let id = 1; id <= image.tree.nodes.size(); id++) {
        let node = astNode(image.tree, id);
        let fields = makeAstValues();
        for (let j = 0; j < node.count; j++) {
            let field = astAt(image.tree, id, j);
            if (field.child > 0) { field.child += offset; }
            fields.push(field);
        }
        let made = astMake(tree, node.kind, AstSpan(owner, 0, 0), fields);
        if (made.error != "") { return made; }
    }
    return AstResult(offset + image.root, "");
}

specialize RuleUnits = std.Map(String, Int);
struct RuleGraph {
    let root: String;
    let tree: AstTree;
    let sources: SourceFiles;
    let imports: TypeArgs;
    let files: RuleUnits;
    let functions: AstValues;
}

// A virtual source file keeps rules disjoint from source files. An archive is
// one namespace. Zero in the cache marks the active recursion stack.
@private func rulePackage(graph: RuleGraph, path: String, pkg: ElpPackage, depth: Int) -> AstResult {
    if (depth > 64) { return AstResult(0, "syntax dependency depth exceeded"); }
    if (graph.files.contains(path)) {
        let cached = graph.files.getOr(path, 0);
        if (cached == 0) { return AstResult(0, "cyclic syntax dependency: " + path); }
        return AstResult(cached, "");
    }
    if (pkg.error != "") { return AstResult(0, path + ": " + pkg.error); }
    let tree = graph.tree;
    let owner = addSource(graph.sources, indexSource(path, ""));
    if (owner == 0) { return AstResult(0, "cannot register syntax package " + path); }
    graph.files.put(path, 0);
    let found = false;
    for (let i = 0; i < pkg.records.size(); i++) {
        let row = pkg.records.getOr(i, emptyRecord());
        if (!startsWith(row.key, "ast/")) { continue; }
        let result = importProgram(tree, decodeAst(pkg, row), owner);
        if (result.error != "") { return AstResult(0, path + ": " + result.error); }
        let program = astNode(tree, result.id);
        for (let j = 0; j < program.count; j++) {
            let field = astAt(tree, result.id, j);
            if (astNode(tree, field.child).kind == "ImportDecl") { continue; }
            graph.functions.push(field);
            found = true;
        }
    }
    if (!found) { return AstResult(0, "missing syntax functions: " + path); }
    for (let i = 0; i < pkg.records.size(); i++) {
        let row = pkg.records.getOr(i, emptyRecord());
        if (startsWith(row.key, "import/")) {
            let dep = row.key[7:len(row.key)];
            if (!validImportName(dep)) { return AstResult(0, "invalid syntax dependency: " + dep); }
            let file = locateArchive(graph.root, parentPath(path), graph.root, dep);
            if (!endsWith(file, ".elp")) { return AstResult(0, "missing syntax dependency: " + dep); }
            let child = rulePackage(graph, file, readElp(file), depth + 1);
            if (child.error != "") { return child; }
            graph.imports.put(toString(owner) + ":" + toString(child.id), dep);
        } else if (!startsWith(row.key, "ast/") && !startsWith(row.key, "ir/") && !startsWith(row.key, "grammar/")) {
            if (row.required) { return AstResult(0, "unsupported syntax record: " + row.key); }
            continue;
        }
        if (row.version != Int64(1)) { return AstResult(0, "unsupported syntax record version: " + row.key); }
    }
    graph.files.put(path, owner);
    return AstResult(owner, "");
}

struct SyntaxArchive { let grammar: String; let program: Int; let error: String; }

func archiveSyntax(tree: AstTree, sources: SourceFiles, imports: TypeArgs, root: String, path: String) -> SyntaxArchive {
    let pkg = readElp(path);
    if (pkg.error != "") { return SyntaxArchive("", 0, pkg.error); }
    let grammar = "";
    let rules = emptyRecord();
    for (let i = 0; i < pkg.records.size(); i++) {
        let row = pkg.records.getOr(i, emptyRecord());
        if (row.key == "ast/rules.e") { rules = row; }
        else if (startsWith(row.key, "grammar/")) {
            if (grammar != "" || row.length == 0) { return SyntaxArchive("", 0, "expected one nonempty grammar"); }
            let text = std.Vector(UInt8)();
            for (let j = 0; j < row.length; j++) {
                if (!text.appendByte(Int(pkg.bytes.state.data[row.offset + j]))) { return SyntaxArchive("", 0, "invalid grammar"); }
            }
            grammar = text.toString();
        }
    }
    if (grammar == "" || rules.key == "") { return SyntaxArchive("", 0, "expected grammar and ast/rules.e"); }
    let graph = RuleGraph(root, tree, sources, imports, makeRuleUnits(), makeAstValues());
    let loaded = rulePackage(graph, path, pkg, 0);
    if (loaded.error != "") { return SyntaxArchive("", 0, loaded.error); }
    let result = astMake(tree, "Program", AstSpan(loaded.id, 0, 0), graph.functions);
    if (result.error != "") { return SyntaxArchive("", 0, result.error); }
    return SyntaxArchive(grammar, result.id, "");
}

// Merge templates with the scalar declarations decoded from the same unit.
// The package loader has already resolved imports in dependency order.
func residualTemplates(tree: AstTree, entry: String, file: SourceFile, unit: Int, parsed: AstResult) -> AstResult {
    let archive = parentPath(file.path);
    if (parsed.error != "" || extension(archive) != ".elp") { return parsed; }
    let pkg = readElp(joinPath(projectRoot(canonicalPath(entry).path), archive));
    if (pkg.error != "") { return AstResult(0, pkg.error); }
    for (let i = 0; i < pkg.records.size(); i++) {
        let row = pkg.records.getOr(i, emptyRecord());
        if (row.key != "ast/" + fileName(file.path)) { continue; }
        let program = importProgram(tree, decodeAst(pkg, row), unit);
        if (program.error != "") { return program; }
        let fields = makeAstValues();
        for (let j = 0; j < astNode(tree, parsed.id).count; j++) {
            fields.push(astAt(tree, parsed.id, j));
        }
        for (let j = 0; j < astNode(tree, program.id).count; j++) {
            let item = astAt(tree, program.id, j);
            let kind = astNode(tree, item.child).kind;
            if (kind == "ImportDecl") { continue; }
            if (kind == "VisibleDecl") { kind = astNode(tree, astGet(tree, item.child, "declaration", 0).child).kind; }
            if (kind != "TemplateDecl") { return AstResult(0, "Unsupported ELP declaration: " + kind); }
            fields.push(item);
        }
        return astMake(tree, "Program", AstSpan(unit, 0, 0), fields);
    }
    return parsed;
}
