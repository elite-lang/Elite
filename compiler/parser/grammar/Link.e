import std.fs;
import compiler.parser.grammar.Reader;
import compiler.source;
import std.strings;

specialize SdfModules = std.Map(String, SdfModule);
struct SdfScope {
    let modules: SdfModules;
    let visible: SdfNames;
    let active: SdfNames;
}

func makeScope() -> SdfScope {
    return SdfScope(makeSdfModules(), makeSdfNames(), makeSdfNames());
}

func origin(m: SdfModule, offset: Int) -> String {
    return formatLocation(m.file, locate(m.file, offset)) + " (" + m.name + ")";
}

func registerSdf(scope: SdfScope, m: SdfModule) -> String {
    if (m.error != "") { return m.error; }
    let modules = scope.modules;
    if (modules.contains(m.name)) {
        let prior = modules.getOr(m.name, m);
        return origin(m, m.header) + ": duplicate module, first declared at " + origin(prior, prior.header);
    }
    modules.put(m.name, m);
    return "";
}

// A module enters active only once. Its self-visibility marks DFS completion.
func visitSdf(scope: SdfScope, m: SdfModule) -> String {
    let active = scope.active;
    let visible = scope.visible;
    let prefix = m.name + ":";
    if (visible.contains(prefix + m.name)) { return ""; }
    active.add(m.name);
    let imports = m.imports;
    for (let i = 0; i < imports.size(); i++) {
        let dep = imports.getOr(i, "");
        let loc = origin(m, m.importAt.getOr(dep, 0));
        if (!scope.modules.contains(dep)) { return loc + ": unknown module " + dep; }
        if (active.contains(dep) && !visible.contains(dep + ":" + dep)) {
            return loc + ": import cycle through " + dep;
        }
        let error = visitSdf(scope, scope.modules.getOr(dep, m));
        if (error != "") { return error; }
        for (let k = 0; k < scope.modules.size(); k++) {
            let name = scope.modules.keyOr(k, "");
            if (visible.contains(dep + ":" + name)) { visible.add(prefix + name); }
        }
    }
    visible.add(prefix + m.name);
    return "";
}

func lastDot(name: String) -> Int {
    let s = view(name);
    let i = s.size() - 1;
    while (i >= 0 && s.byteAt(i) != 46) { i--; }
    return i;
}

func beforeDot(name: String) -> String {
    return view(name).subview(0, lastDot(name)).toString();
}

func afterDotName(name: String) -> String {
    return view(name).subview(lastDot(name) + 1, len(name)).toString();
}

struct Resolved { let name: String; let error: String; }

func resolveSort(scope: SdfScope, m: SdfModule, sort: String) -> Resolved {
    let found = "";
    let visible = scope.visible;
    for (let i = 0; i < scope.modules.size(); i++) {
        let name = scope.modules.keyOr(i, "");
        if (!visible.contains(m.name + ":" + name)) { continue; }
        let local = sort;
        if (startsWith(sort, name + ".")) {
            local = view(sort).subview(len(name) + 1, len(sort)).toString();
        }
        let owner = scope.modules.getOr(name, m);
        let sorts = owner.sorts;
        if (!sorts.contains(local)) { continue; }
        if (found != "") { return Resolved("", "ambiguous sort " + sort + ", qualify with module"); }
        found = name + "." + local;
    }
    if (found == "") { return Resolved("", "unknown sort " + sort); }
    return Resolved(found, "");
}

// A scoped extension may join an existing binding group. Global filters
// would affect parses outside the extension's source range.
func extensionImports(m: SdfModule, result: SdfWords) -> String {
    if (m.error != "") { return m.error; }
    for (let i = 0; i < m.lines.size(); i++) {
        let line = m.lines.getOr(i, SdfLine("", 0, 0, 0, 0));
        let global = line.section == "restrictions" || line.section == "priorities";
        for (let j = line.first; j < line.limit; j++) {
            if (m.words.getOr(j, "") == "reject") { global = true; }
        }
        if (global) {
            return origin(m, line.start) + ": global grammar constraints cannot be scoped; use an existing priority group";
        }
    }
    for (let i = 0; i < m.imports.size(); i++) { result.push(m.imports.getOr(i, "")); }
    return "";
}

// Standalone driver commands discover imports beside the root grammar.
// Register before descending so visitSdf can diagnose cycles consistently.
func registerImports(scope: SdfScope, root: SdfModule, directory: String) -> String {
    for (let i = 0; i < root.imports.size(); i++) {
        let name = root.imports.getOr(i, "");
        if (scope.modules.contains(name)) { continue; }
        let path = resolveWithin(directory, name + ".sdf3");
        if (!path.ok) { return "unknown module " + name; }
        let file = loadSource(path.path);
        if (!file.ok) { return "cannot read module " + name; }
        let dep = readSdf(file);
        if (dep.error != "") { return dep.error; }
        if (dep.name != name) { return "expected module " + name; }
        let error = registerSdf(scope, dep);
        if (error != "") { return error; }
        error = registerImports(scope, dep, directory);
        if (error != "") { return error; }
    }
    return "";
}
