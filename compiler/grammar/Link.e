import compiler.grammar.Operators;
import compiler.grammar.Reader;
import compiler.grammar.Validate;
import compiler.source;
import std.fs;
import std.strings;

// Each module exports its transitive set of qualified sorts. A shared
// dependency contributes its productions only once, even across a diamond.
specialize SdfScopes = std.Map(String, SdfNames);
specialize SdfModules = std.Vector(SdfModule);
struct SdfGraph {
    let operators: OperatorBindings;
    let modules: SdfModules;
    let scopes: SdfScopes;
    let active: SdfNames;
}

func sdfGraph() -> SdfGraph {
    return SdfGraph(makeOperatorBindings(), makeSdfModules(), makeSdfScopes(), makeSdfNames());
}

func resolveSort(scope: SdfNames, name: String) -> String {
    let found = "";
    for (let i = 0; i < scope.size(); i++) {
        let item = scope.getOr(i, "");
        if (item == name || endsWith(item, "." + name)) {
            if (found != "") { return ""; }
            found = item;
        }
    }
    return found;
}

func sortOwner(name: String) -> String {
    let s = view(name);
    let end = s.size() - 1;
    while (end >= 0 && s.byteAt(end) != 46) { end--; }
    if (end < 0) { return name; }
    return s.subview(0, end).toString();
}

func loadSdfGraph(graph: SdfGraph, file: SourceFile, m: SdfModule, directory: String) -> String {
    let error = validateSdf(file, m);
    if (error != "") { return error; }
    let directive = readOperators(graph.operators, m.name, file.text);
    if (directive != "") { return directive; }
    if (!graph.active.add(m.name)) { return "import cycle through " + m.name; }
    let scope = makeSdfNames();
    for (let i = 0; i < m.imports.size(); i++) {
        let dep = m.imports.getOr(i, "");
        if (graph.active.contains(dep)) { return "import cycle through " + dep; }
        if (!graph.scopes.contains(dep)) {
            let path = resolveWithin(directory, dep + ".sdf3");
            if (!path.ok) { return "unknown module " + dep; }
            let source = loadSource(path.path);
            if (!source.ok) { return "cannot read module " + dep; }
            let child = readSdf(source);
            if (child.error != "") { return child.error; }
            if (child.name != dep) { return "expected module " + dep; }
            let problem = loadSdfGraph(graph, source, child, directory);
            if (problem != "") { return problem; }
        }
        let imported = graph.scopes.getOr(dep, makeSdfNames());
        for (let j = 0; j < imported.size(); j++) { scope.add(imported.getOr(j, "")); }
    }
    for (let i = 0; i < m.sorts.size(); i++) {
        scope.add(m.name + "." + m.sorts.getOr(i, ""));
    }
    // The original standalone --parse dialect permits implicit local sorts.
    if (m.imports.size() == 0 && graph.active.size() == 1) {
        for (let i = 0; i < m.lines.size(); i++) {
            let line = m.lines.getOr(i, SdfLine("", 0, 0, 0, 0));
            if (line.section == "syntax") {
                scope.add(m.name + "." + sortOwner(m.words.getOr(line.first, "")));
            }
        }
    }
    graph.active.erase(m.name);
    graph.scopes.put(m.name, scope);
    graph.modules.push(m);
    return "";
}
