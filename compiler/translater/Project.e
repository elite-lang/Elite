import compiler.package.SyntaxArchive;
import compiler.translater.FunctionFactories;
import compiler.translater.ObjectViews;
import compiler.translater.Namespaces;
import compiler.translater.Annotations;
import compiler.translater.Macros;
import compiler.translater.declarations.RuleEval;
import compiler.translater.Script;
import compiler.translater.Extensions;
import compiler.translater.Templates;
import compiler.translater.VariantRules;
import compiler.translater.ResultRules;
import compiler.parser.grammar;
import std.bitset;
import compiler.translater.declarations.Syntax;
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
import compiler.translater.declarations.Generics;
import compiler.translater.declarations.StdExpand;
import compiler.translater.Semantics;
import compiler.package.Standard;
import std.io;
import std.fs;
import std.strings;

@private func snapshot(files: SourceFiles, id: Int) -> SourceFile {
    return files.getOr(id - 1, SourceFile("", "", 0, makeLineStarts(), false));
}

@private func rememberImport(a: Analysis, unit: Int, imported: Int, qualifier: String) -> Void {
    a.names.imports.put(toString(unit) + ":" + toString(imported), qualifier);
    let list = a.names.importQualifiers.getOr(unit, makeQualifierList());
    if (!a.names.importQualifiers.contains(unit)) { a.names.importQualifiers.put(unit, list); }
    for (let i = 0; i < list.size(); i++) {
        if (list.getOr(i, "") == qualifier) { return; }
    }
    list.push(qualifier);
}

// Template bodies import providers such as std.records. Those modules must
// become direct dependencies before visibility is computed.
@private func attachTemplateImports(entry: String, files: SourceFiles, graph: PackageGraph, order: SourceNames, name: String, needed: SourceNames) -> String {
    let empty = PackageUnit("", 0, makeDependencies());
    let unit = graph.getOr(unitIndex(graph, name), empty);
    for (let j = 0; j < needed.size(); j++) {
        let path = needed.getOr(j, "");
        if (!startsWith(path, "std.")) {
            let error = loadSelectedImport(entry, name, path, files, graph, order);
            if (error != "") { return error; }
            continue;
        }
        let target = path;
        if (startsWith(path, "std.")) { target = "@" + path; }
        if (unitIndex(graph, target) < 0) {
            if (!startsWith(target, "@std.") || standardSource(target) == "") {
                return path + ": unknown template import";
            }
            let imports = makeDependencies();
            let deps = makeSourceNames();
            if (!standardImports(target, deps)) { return "too many imports"; }
            for (let k = 0; k < deps.size(); k++) {
                if (!imports.push(Dependency(deps.getOr(k, ""), "", ""))) { return "too many imports"; }
            }
            if (!graph.push(PackageUnit(target, 0, imports)) || !order.push(target)) { return "too many imports"; }
        }
        let imports = unit.imports.clone();
        let present = false;
        for (let k = 0; k < imports.size(); k++) {
            if (imports.getOr(k, Dependency("", "", "")).unit == target) { present = true; }
        }
        if (!present && !imports.push(Dependency(target, "", path))) { return "too many imports"; }
        unit = PackageUnit(unit.name, unit.fileId, imports);
        if (!graph.set(unitIndex(graph, name), unit)) { return "too many imports"; }
    }
    return "";
}

func locationOf(a: Analysis, files: SourceFiles, id: Int) -> String {
    let node = astNode(a.tree, id);
    let file = snapshot(files, node.span.file);
    return formatLocation(file, locate(file, node.span.begin));
}

@private func loadAst(a: Analysis, grammar: LR, bindings: Bindings, file: SourceFile, fileId: Int, ranges: SyntaxScopes, style: String) -> AstResult {
    let parsed = parseScoped(grammar, file.text, 0, ranges);
    if (parsed.roots.size() == 0) {
        let message = "unexpected input";
        if (style != "") {
            if (parsed.offset == file.byteLength) { message = "unexpected end"; }
            message = message + " at byte " + toString(parsed.offset);
        }
        return AstResult(0, formatDiagnostic(file, parsed.offset, parsed.offset, message, style));
    }
    let result = implode(a.tree, parsed, file.text, fileId, bindings);
    if (result.error != "") { return AstResult(0, file.path + ": " + result.error); }
    if (kindOf(a.tree, result.id) != "Program") {
        return AstResult(0, file.path + ": expected a Program AST");
    }
    return result;
}

// Directly imported source packages may extend the grammar for this file.
// Build a fresh table and bindings so sibling files do not inherit extensions.
func loadExtended(a: Analysis, base: SourceFile, paths: SdfNames, file: SourceFile, fileId: Int, sites: SyntaxSites, style: String, active: SyntaxExtensions, entry: String, files: SourceFiles) -> AstResult {
    let scope = makeScope();
    let core = readSdf(base);
    let error = registerSdf(scope, core);
    if (error == "") { error = registerImports(scope, core, parentPath(absolutePath(base.path).path)); }
    let imports = core.name;
    for (let i = 0; i < paths.size(); i++) {
        if (error != "") { return AstResult(0, error); }
        let path = paths.getOr(i, "");
        let ext = readSdf(loadSource(path));
        error = registerSdf(scope, ext);
        imports = imports + " " + ext.name;
    }
    // Mask import statements byte for byte. Diagnostics and expansion spans
    // still refer to the unmodified source in SourceFiles.
    let masked = std.Vector(UInt8)();
    let text = view(file.text);
    let cursor = 0;
    let ranges = makeSyntaxScopes();
    for (let i = 0; i < sites.size(); i++) {
        let site = sites.getOr(i, SyntaxSite("", 0, 0, 0, 0));
        if (lookupSyntax(active, site.name).name == "") {
            error = registerSyntax(active, a, files, site.name, entry, file.path);
            if (error != "") { return AstResult(0, formatLocation(file, locate(file, site.start)) + ": " + error); }
            let item = lookupSyntax(active, site.name);
            let ext = readSdf(indexSource(site.name + ".e", item.grammar));
            if (ext.name != site.name) { return AstResult(0, "expected syntax module " + site.name); }
            error = registerSdf(scope, ext);
            if (error != "") { return AstResult(0, error); }
            imports = imports + " " + ext.name;
        }
        ranges.push(SyntaxRange(site.name, site.next, site.end));
        masked.append(text[cursor:site.start]);
        for (let j = site.start; j < site.next; j++) {
            let c = text.byteAt(j);
            if (c == 10 || c == 13) { masked.appendByte(c); }
            else { masked.appendByte(32); }
        }
        cursor = site.next;
    }
    let input = file;
    if (sites.size() > 0) {
        masked.append(text[cursor:text.size()]);
        input = indexSource(file.path, masked.toString());
    }
    let root = readSdf(indexSource(file.path, "syntax PackageSyntax\nuse " + imports + "\n"));
    if (error == "") { error = registerSdf(scope, root); }
    let table = makeSdfTable();
    let bindings = builtinBindings();
    if (error == "") { error = compileSdf(scope, root, core.name + ".Program", table); }
    if (error == "") { error = extensionBindings(bindings, scope, root, table); }
    if (error != "") { return AstResult(0, error); }
    return loadAst(a, buildLR(table, bitSet(0)), bindings, input, fileId, ranges, style);
}

// Signatures are collected before bodies. Imports expose only direct
// dependencies; loading a dependency does not re-export its own imports.
func analyzeProject(grammar: LR, bindings: Bindings, entry: String, a: Analysis, files: SourceFiles, base: SourceFile, style: String = "") -> Int {
    let graph = makePackageGraph();
    let order = makeSourceNames();
    let error = loadPackage(entry, files, graph, order, true);
    if (error != "") { eprintln(error); return 1; }
    let roots = makeNodeRefs();
    let macros = makeSymbols();
    let namespaceExports = makeSpaceNames();
    let trusted = makeAssigned();
    let policy = inferencePolicy();
    let checks = registeredChecks(a);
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
        // IRNode and IRFrame are compiler handles without a target ABI.
        if (name == "library/compiler/ir.e" && file.path != canonicalPath(entry).path) { continue; }
        let firstNode = a.tree.nodes.size() + 1;
        // The built-in inference policy uses compile-time Type reflection.
        // Its scalar conversion rules run in the bootstrap type checker.
        if (endsWith(file.path, "/inference/rules.e") && file.path != canonicalPath(entry).path) {
            if (policy != file.text) {
                eprintln(file.path + ": unsupported custom inference policy");
                return 1;
            }
        }
        // The generated retain/release operations implement the standard view hooks.
        if (endsWith(file.path, "/" + replace(objectGrammarName(), ".", "/") + ".e") && file.path != canonicalPath(entry).path) {
            if (file.text != objectViewPolicy()) {
                eprintln(file.path + ": unsupported custom object view policy");
                return 1;
            }
            continue;
        }
        let paths = makeSdfNames();
        let generators = makeQualifierList();
        if (view(file.text).trim().startsWith("syntax ")) {
            let definition = readSdf(file);
            if (definition.error != "") { eprintln(definition.error); return 1; }
            // Leave the following declarations at their original byte offsets.
            let body = view(file.text);
            let limit = definition.file.byteLength;
            if (body[limit:body.size()].trim() == "") {
                file = indexSource(file.path, "");
            } else {
                paths.add(file.path);
                let masked = std.Vector(UInt8)();
                for (let j = 0; j < limit; j++) {
                    let c = body.byteAt(j);
                    if (c == 10 || c == 13) { masked.appendByte(c); }
                    else { masked.appendByte(32); }
                }
                masked.append(body[limit:body.size()]);
                file = indexSource(file.path, masked.toString());
            }
        }
        for (let j = 0; j < unit.imports.size(); j++) {
            let dep = unit.imports.getOr(j, Dependency("", "", ""));
            let imported = graph.getOr(unitIndex(graph, dep.unit), empty);
            let key = toString(unit.fileId) + ":" + toString(imported.fileId);
            if (startsWith(dep.qualifier, "$block:")) {
                a.names.imports.put("$block:" + key, dep.qualifier[7:]);
                continue;
            }
            rememberImport(a, unit.fileId, imported.fileId, dep.qualifier);
            if (imported.fileId <= 0 || dep.qualifier == objectGrammarName()) { continue; }
            let source = snapshot(files, imported.fileId);
            if (!view(source.text).trim().startsWith("syntax ")) { continue; }
            // Only members of this import may supply its semantic predicates.
            // Looking at every .e file in the directory would activate unrelated siblings.
            if (!paths.add(source.path)) { continue; }
            for (let k = 0; k < unit.imports.size(); k++) {
                let member = unit.imports.getOr(k, Dependency("", "", ""));
                if (member.qualifier != dep.qualifier) { continue; }
                let provider = graph.getOr(unitIndex(graph, member.unit), empty);
                let diagnostic = registerProvider(checks, unit.fileId, provider.fileId, source.path, dep.qualifier, generators);
                if (diagnostic != "") { eprintln(diagnostic); return 1; }
            }
        }
        let result = AstResult(0, "");
        let active = makeSyntaxExtensions();
        let sites = makeSyntaxSites();
        if (!embedded && find(view(file.text), "import") >= 0) {
            let bad = scanImports(view(file.text), makeSourceImports(), sites, entry, file.path);
            if (bad >= 0) { eprintln(formatLocation(file, locate(file, bad)) + ": invalid import"); return 1; }
        }
        if (paths.size() == 0 && sites.size() == 0) {
            result = loadAst(a, grammar, bindings, file, unit.fileId, makeSyntaxScopes(), style);
            result = residualTemplates(a.tree, entry, file, unit.fileId, result);
        } else { result = loadExtended(a, base, paths, file, unit.fileId, sites, style, active, entry, files); }
        if (result.error != "") { eprintln(result.error); return 1; }
        for (let k = 0; k < active.size(); k++) {
            let item = active.getOr(k, noExtension());
            if (item.views == "") { continue; }
            let views = false;
            for (let j = 0; j < unit.imports.size(); j++) {
                let dep = unit.imports.getOr(j, Dependency("", "", ""));
                if (dep.qualifier == item.views) { views = true; }
            }
            if (!views) {
                let program = astNode(a.tree, result.id);
                for (let j = 0; j < program.count; j++) {
                    let member = astAt(a.tree, result.id, j);
                    if (objectKind(kindOf(a.tree, member.child))) {
                        eprintln(locationOf(a, files, member.child) + ": Unknown package: " + item.views);
                        return 1;
                    }
                }
            }
        }
        for (let k = 0; k < active.size(); k++) {
            let item = active.getOr(k, noExtension());
            let root = item.root;
            if (item.rules != "") {
                let source = indexSource("@" + item.name, item.rules);
                let rulesId = addSource(files, source);
                if (rulesId == 0) { eprintln("Cannot register " + item.name); return 1; }
                let rules = loadAst(a, grammar, bindings, source, rulesId, makeSyntaxScopes(), style);
                if (rules.error != "") { eprintln(rules.error); return 1; }
                root = rules.id;
            }
            if (root == 0) { continue; }
            result = expandRules(a, result.id, root, files);
            if (result.error != "") { eprintln(item.name + ": " + result.error); return 1; }
        }
        // Expand standard templates here so syntax and macros see the
        // specialized declarations. StdExpand also records imports such as
        // std.records; the earlier file expander dropped those imports.
        let needed = makeSourceNames();
        result = expandTemplates(a, grammar, bindings, files, result.id, needed);
        if (result.error != "") { eprintln(file.path + ": " + result.error); return 1; }
        let attached = attachTemplateImports(entry, files, graph, order, name, needed);
        if (attached != "") { eprintln(attached); return 1; }
        unit = graph.getOr(unitIndex(graph, name), empty);
        result = requestGenerators(a.tree, result.id, generators);
        if (result.error != "") { eprintln(result.error); return 1; }
        result = expandSyntax(a, result.id, files);
        if (result.error != "") { eprintln(result.error); return 1; }
        if (!embedded && file.path == canonicalPath(entry).path) {
            result = scriptEntry(a.tree, result.id);
            if (result.error != "") { eprintln(result.error); return 1; }
        }
        a.names.files.put(unit.fileId, name);
        result = expandNamespaces(a, result.id, namespaceExports, firstNode);
        if (result.error != "") { eprintln(file.path + ": " + result.error); return 1; }
        result = expandMacros(a, result.id, macros);
        if (result.error != "") { eprintln(file.path + ": " + result.error); return 1; }
        result = expandFunctionFactories(a.tree, result.id);
        if (result.error != "") { eprintln(file.path + ": " + result.error); return 1; }
        result = expandAnnotations(a.tree, result.id);
        if (result.error != "") { eprintln(file.path + ": " + result.error); return 1; }
        result = normalizeReturns(a.tree, result.id, firstNode);
        if (result.error != "") { eprintln(file.path + ": " + result.error); return 1; }
        // Only register declarations for trusted modules containing native intrinsics.
        roots.put(unit.fileId, result.id);
        if (embedded) { trusted.add(unit.fileId); }
    }
    for (let i = 0; i < order.size(); i++) {
        let name = order.getOr(i, "");
        let unit = graph.getOr(unitIndex(graph, name), empty);
        let root = roots.getOr(unit.fileId, 0);
        if (root == 0) { continue; }
        let needed = makeSourceNames();
        let expanded = expandTemplates(a, grammar, bindings, files, root, needed);
        if (expanded.error != "") { eprintln(expanded.error); return 1; }
        roots.put(unit.fileId, expanded.id);
        let attached = attachTemplateImports(entry, files, graph, order, name, needed);
        if (attached != "") { eprintln(attached); return 1; }
    }
    for (let i = 0; i < order.size(); i++) {
        let name = order.getOr(i, "");
        let unit = graph.getOr(unitIndex(graph, name), empty);
        if (roots.getOr(unit.fileId, 0) != 0 && unit.fileId > 0) { continue; }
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
        // IRNode and IRFrame are compiler handles without a target ABI.
        if (name == "library/compiler/ir.e" && file.path != canonicalPath(entry).path) { continue; }
        // Inference rules stay loaded so operatorToken and the conversion
        // policy resolve. Typed IR and object lowering omit these functions.
        if (endsWith(file.path, "/inference/rules.e") && file.path != canonicalPath(entry).path) {
            if (policy != file.text) {
                eprintln(file.path + ": unsupported custom inference policy");
                return 1;
            }
        }
        if (endsWith(file.path, "/library/oo/views.e") && file.path != canonicalPath(entry).path) { continue; }
        for (let j = 0; j < unit.imports.size(); j++) {
            let dep = unit.imports.getOr(j, Dependency("", "", ""));
            let imported = graph.getOr(unitIndex(graph, dep.unit), empty);
            let key = toString(unit.fileId) + ":" + toString(imported.fileId);
            if (startsWith(dep.qualifier, "$block:")) {
                a.names.imports.put("$block:" + key, dep.qualifier[7:]);
                continue;
            }
            rememberImport(a, unit.fileId, imported.fileId, dep.qualifier);
        }
        let firstNode = a.tree.nodes.size() + 1;
        let result = loadAst(a, grammar, bindings, file, unit.fileId, makeSyntaxScopes(), style);
        result = residualTemplates(a.tree, entry, file, unit.fileId, result);
        if (result.error != "") { eprintln(result.error); return 1; }
        result = expandSyntax(a, result.id, files);
        if (result.error != "") { eprintln(result.error); return 1; }
        result = expandNamespaces(a, result.id, namespaceExports, firstNode);
        if (result.error != "") { eprintln(file.path + ": " + result.error); return 1; }
        result = expandMacros(a, result.id, macros);
        if (result.error != "") { eprintln(file.path + ": " + result.error); return 1; }
        result = expandFunctionFactories(a.tree, result.id);
        if (result.error != "") { eprintln(file.path + ": " + result.error); return 1; }
        result = expandAnnotations(a.tree, result.id);
        if (result.error != "") { eprintln(file.path + ": " + result.error); return 1; }
        result = normalizeReturns(a.tree, result.id, firstNode);
        if (result.error != "") { eprintln(file.path + ": " + result.error); return 1; }
        let needed = makeSourceNames();
        let expanded = expandTemplates(a, grammar, bindings, files, result.id, needed);
        if (expanded.error != "") { eprintln(expanded.error); return 1; }
        let attached = attachTemplateImports(entry, files, graph, order, name, needed);
        if (attached != "") { eprintln(attached); return 1; }
        a.names.files.put(unit.fileId, name);
        roots.put(unit.fileId, expanded.id);
        if (embedded) { trusted.add(unit.fileId); }
    }
    for (let i = 0; i < order.size(); i++) {
        let name = order.getOr(i, "");
        let unit = graph.getOr(unitIndex(graph, name), empty);
        let root = roots.getOr(unit.fileId, 0);
        if (root == 0) { continue; }
        registerUnit(a, root);
        if (a.issues.size() > 0) { break; }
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
            if (startsWith(dep.qualifier, "$block:")) { continue; }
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
    if (a.issues.size() == 0) { checkLiteralDemands(a); }
    if (a.issues.size() == 0) { internRecords(a); }
    if (a.issues.size() == 0) { specializeInstances(a); }
    if (a.issues.size() == 0) { runChecks(a, checks, roots); }
    if (a.issues.size() > 0) {
        let issue = a.issues.getOr(0, Issue(0, ""));
        let span = astNode(a.tree, issue.node).span;
        let file = snapshot(files, span.file);
        eprintln(formatDiagnostic(file, span.begin, span.end, issue.message, style));
        if (style == "pretty") {
            for (let i = 1; i < a.issues.size(); i++) {
                let note = a.issues.getOr(i, Issue(0, ""));
                if (note.node == 0) { eprintln("note: " + note.message); }
                else {
                    let site = astNode(a.tree, note.node).span;
                    eprintln(formatDiagnostic(snapshot(files, site.file), site.begin, site.end, note.message, style, "note"));
                }
            }
        }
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

func analyzeEntry(grammar: LR, bindings: Bindings, entry: String, dump: Bool, base: SourceFile, style: String = "") -> Int {
    let a = analysis(astTree());
    let files = makeSourceFiles();
    if (analyzeProject(grammar, bindings, entry, a, files, base, style) != 0) { return 1; }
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
