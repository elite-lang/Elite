import compiler.typesystem.inference.Shapes;
import compiler.typesystem.inference.Policy;
import compiler.parser.implode;
import compiler.translater.declarations.Reflection;
import compiler.ast;
import compiler.parser.sglr;
import compiler.package;
import compiler.source;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.translater.statements.Statements;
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

@private func loadAst(a: Analysis, grammar: LR, bindings: Bindings, file: SourceFile, fileId: Int) -> AstResult {
    let parsed = parseBytes(grammar, file.text, 0);
    if (parsed.roots.size() == 0) {
        return AstResult(0, formatLocation(file, locate(file, parsed.offset)) + ": unexpected input");
    }
    let result = implode(a.tree, parsed, file.text, fileId, bindings);
    if (result.error != "") { return AstResult(0, file.path + ": " + result.error); }
    if (kindOf(a.tree, result.id) != "Program") {
        return AstResult(0, file.path + ": expected a Program AST");
    }
    return result;
}

// Signatures are collected before bodies. Imports expose only direct
// dependencies; loading a dependency does not re-export its own imports.
func analyzeProject(grammar: LR, bindings: Bindings, entry: String, a: Analysis, files: SourceFiles) -> Int {
    let graph = makePackageGraph();
    let order = makeSourceNames();
    let error = loadPackage(entry, files, graph, order, true);
    if (error != "") { eprintln(error); return 1; }
    let roots = makeNodeRefs();
    let trusted = makeAssigned();
    let policy = inferencePolicy();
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
        if (unit.fileId <= 0) { eprintln("Unsupported binary module: " + name); return 1; }
        let file = snapshot(files, unit.fileId);
        // The built-in inference policy uses compile-time Type reflection.
        // Its scalar conversion rules run in the bootstrap type checker.
        if (endsWith(file.path, "/inference/rules.e") && file.path != canonicalPath(entry).path) {
            if (policy != file.text) {
                eprintln(file.path + ": unsupported custom inference policy");
                return 1;
            }
            continue;
        }
        let result = loadAst(a, grammar, bindings, file, unit.fileId);
        if (result.error != "") { eprintln(result.error); return 1; }
        a.names.files.put(unit.fileId, name);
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
            let key = toString(unit.fileId) + ":" + toString(imported.fileId);
            a.names.imports.put(key, dep.qualifier);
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

@private func bindingLocation(a: Analysis, files: SourceFiles, id: Int) -> String {
    let node = astNode(a.tree, id);
    let file = snapshot(files, node.span.file);
    let start = node.span.begin;
    let bytes = view(file.text);
    while (start < node.span.end && bytes.byteAt(start) <= 32) { start++; }
    let pos = locate(file, start);
    return a.names.files.getOr(node.span.file, file.path) + ":" + toString(pos.line) + ":" + toString(pos.column);
}

func analyzeEntry(grammar: LR, bindings: Bindings, entry: String, dump: Bool) -> Int {
    let a = analysis(astTree());
    let files = makeSourceFiles();
    if (analyzeProject(grammar, bindings, entry, a, files) != 0) { return 1; }
    if (!dump) { println("checked"); return 0; }
    for (let i = 0; i < a.types.size(); i++) {
        let id = a.types.keyOr(i, 0);
        let kind = kindOf(a.tree, id);
        if (kind == "CallExpr") {
            let callee = childOf(a.tree, id, "callee");
            let target = a.bindings.getOr(callee, 0);
            if (target != 0) {
                println(bindingLocation(a, files, id) + " CallExpr " + callName(a.tree, callee) + " : " +
                    a.types.getOr(id, "") + " -> " + bindingLocation(a, files, target));
            }
        }
        if (kind == "VarDecl" || kind == "ConstDecl" || kind == "Parameter" || kind == "FunctionDecl") {
            println(locationOf(a, files, id) + " " + declName(a.tree, id) + ": " + a.types.getOr(id, ""));
        }
    }
    return 0;
}
