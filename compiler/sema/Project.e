import compiler.sema.Reflection;
import compiler.ast;
import compiler.grammar;
import compiler.parser;
import compiler.package;
import compiler.source;
import compiler.sema.Model;
import compiler.sema.Statements;
import std.io;
import std.fs;
import std.strings;

@private func snapshot(files: SourceFiles, id: Int) -> SourceFile {
    return files.getOr(id - 1, SourceFile("", "", 0, makeLineStarts(), false));
}

func locationOf(a: Analysis, files: SourceFiles, id: Int) -> String {
    let node = astNode(a.tree, id);
    let file = snapshot(files, node.span.file);
    return formatLocation(file, locate(file, node.span.begin));
}

@private func loadAst(a: Analysis, grammar: Grammar, file: SourceFile, fileId: Int) -> AstResult {
    let parsed = parseGuarded(grammar.rules, file.text, grammar.guards);
    if (!parsed.accepted) {
        return AstResult(0, formatLocation(file, locate(file, parsed.offset)) + ": unexpected input");
    }
    let ctx = Implosion(grammar, parsed.graph, file.text, a.tree, true, fileId);
    let args = makeAstValues();
    let problem = implodeUnique(ctx, parsed, args);
    if (problem != "") { return AstResult(0, file.path + ": " + problem); }
    let root = args.getOr(0, astText("", ""));
    if (args.size() != 1 || kindOf(a.tree, root.child) != "Program") {
        return AstResult(0, file.path + ": expected a Program AST");
    }
    return AstResult(root.child, "");
}

// Signatures are collected before bodies. Imports expose only direct
// dependencies; loading a dependency does not re-export its own imports.
func analyzeProject(grammar: Grammar, grammarPath: String, entry: String, a: Analysis, files: SourceFiles) -> Int {
    let graph = makePackageGraph();
    let order = makeSourceNames();
    let error = loadPackage(entry, files, graph, order, true);
    if (error != "") { eprintln(error); return 1; }
    let roots = makeNodeRefs();
    let trusted = makeAssigned();
    let parserDir = parentPath(absolutePath(grammarPath).path);
    let policyPath = joinPath(parentPath(parentPath(parserDir)), "library/inference/rules.e");
    let empty = PackageUnit("", 0, makeDependencies());
    for (let i = 0; i < order.size(); i++) {
        let name = order.getOr(i, "");
        let unit = graph.getOr(unitIndex(graph, name), empty);
        let embedded = unit.fileId == 0 && startsWith(name, "@std.");
        if (embedded) {
            let source = standardSource(name);
            if (source == "") { eprintln("Missing standard module: " + name); return 1; }
            let id = addSource(files, indexSource(name, source));
            unit = PackageUnit(name, id, unit.imports);
            if (id == 0 || !graph.set(unitIndex(graph, name), unit)) { return 1; }
        }
        if (unit.fileId == 0) { eprintln("Unsupported binary module: " + name); return 1; }
        let file = snapshot(files, unit.fileId);
        // The built-in inference policy uses compile-time Type reflection.
        // Its scalar conversion rules run in the bootstrap type checker.
        if (endsWith(file.path, "/inference/rules.e") && file.path != canonicalPath(entry).path) {
            let policy = readFile(policyPath);
            if (!policy.ok || policy.text != file.text) {
                eprintln(file.path + ": unsupported custom inference policy");
                return 1;
            }
            continue;
        }
        let result = loadAst(a, grammar, file, unit.fileId);
        if (result.error != "") { eprintln(result.error); return 1; }
        registerUnit(a, result.id);
        // Only register declarations for trusted modules containing native intrinsics.
        roots.put(unit.fileId, result.id);
        if (embedded) { trusted.add(unit.fileId); }
    }
    for (let i = 0; i < order.size(); i++) {
        let name = order.getOr(i, "");
        let unit = graph.getOr(unitIndex(graph, name), empty);
        let root = roots.getOr(unit.fileId, 0);
        if (root == 0) { continue; }
        let visible = makeAssigned();
        let qualifiers = makeQualifiers();
        for (let j = 0; j < unit.imports.size(); j++) {
            let dep = unit.imports.getOr(j, Dependency("", "", ""));
            let imported = graph.getOr(unitIndex(graph, dep.unit), empty);
            visible.add(imported.fileId);
            let members = qualifiers.getOr(dep.qualifier, makeAssigned());
            members.add(imported.fileId);
            qualifiers.put(dep.qualifier, members);
        }
        bindRequirements(a, root, unit, graph);
        if (a.issues.size() > 0) { break; }
        prepareRecords(a, root, visible, qualifiers);
        if (a.issues.size() > 0) { break; }
        if (!trusted.contains(unit.fileId)) { checkUnit(a, root, visible); }
        if (a.issues.size() > 0) { break; }
    }
    if (a.issues.size() == 0) { checkInstances(a); }
    if (a.issues.size() > 0) {
        let issue = a.issues.getOr(0, Issue(0, ""));
        eprintln(locationOf(a, files, issue.node) + ": " + issue.message);
        return 1;
    }
    return 0;
}

func analyzeEntry(grammar: Grammar, grammarPath: String, entry: String, dump: Bool) -> Int {
    let a = analysis(astTree());
    let files = makeSourceFiles();
    if (analyzeProject(grammar, grammarPath, entry, a, files) != 0) { return 1; }
    if (!dump) { println("checked"); return 0; }
    for (let i = 0; i < a.types.size(); i++) {
        let id = a.types.keyOr(i, 0);
        let kind = kindOf(a.tree, id);
        if (kind == "VarDecl" || kind == "ConstDecl" || kind == "Parameter" || kind == "FunctionDecl") {
            println(locationOf(a, files, id) + " " + declName(a.tree, id) + ": " + a.types.getOr(id, ""));
        }
    }
    return 0;
}
