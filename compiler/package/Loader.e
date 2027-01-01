import compiler.elp.Manifest;
import compiler.package.Sources;
import compiler.package.Imports;
import compiler.source;
import std.fs;
import std.strings;

struct Project { let root: String; let parent: String; let marked: Bool; let archives: ElpArchives; }

@private func projectFor(entry: String) -> Project {
    let dir = entry;
    if (!isDirectory(entry)) { dir = parentPath(entry); }
    let base = dir;
    while (true) {
        if (isFile(joinPath(base, ".elite-root"))) {
            if (base == dir) { return Project(base, base, true, makeElpArchives()); }
            return Project(base, parentPath(dir), true, makeElpArchives());
        }
        let up = parentPath(base);
        if (up == base) { break; }
        base = up;
    }
    return Project(parentPath(dir), parentPath(dir), false, makeElpArchives());
}

@private func relative(root: String, path: String) -> String {
    if (root == path) { return "."; }
    let start = len(root);
    if (!endsWith(root, "/")) { start++; }
    return path[start:len(path)];
}

// Match the embedded module names from library/std/modules. Templates are
// instantiated later and are not source imports.
@private func standard(name: String, units: SourceNames) -> Bool {
    let modules = ["std.bitset", "std.errors", "std.fs", "std.hash", "std.io", "std.map",
                   "std.math", "std.memory", "std.process", "std.records", "std.strings", "std.vector"];
    for (let i = 0; i < len(modules); i++) {
        if (name == "std" || name == modules[i]) {
            if (!units.push("@" + modules[i])) { return false; }
        }
    }
    return units.size() > 0;
}

@private func expand(project: Project, path: String, units: SourceNames) -> String {
    if (!isDirectory(path)) {
        if (extension(path) == ".elp") {
            let archives = project.archives;
            let index = archiveIndex(archives, path);
            let item = manifestFor(path);
            if (index < 0) {
                let problem = loadManifest(item);
                if (problem != "") { return path + ": ELP: " + problem; }
                if (!archives.push(item)) { return "too many archives"; }
            } else { item = archives.getOr(index, item); }
            let prefix = relative(project.root, path) + "/";
            let members = item.members;
            for (let i = 0; i < members.size(); i++) {
                if (!units.push(prefix + members.getOr(i, ""))) { return "too many sources"; }
            }
            return "";
        }
        if (extension(path) != ".e" || !isFile(path)) { return "expected a directory or .e file: " + path; }
        if (!units.push(relative(project.root, path))) { return "too many sources"; }
        return "";
    }
    let names = makeSourceNames();
    if (!collectSources(path, names)) { return "cannot enumerate sources: " + path; }
    if (names.size() == 0) { return "No .e files in " + path; }
    for (let i = 0; i < names.size(); i++) {
        if (!units.push(relative(project.root, joinPath(path, names.getOr(i, ""))))) { return "too many sources"; }
    }
    return "";
}

@private func lookup(project: Project, unit: String, name: String, units: SourceNames) -> String {
    let root = project.root;
    let local = parentPath(joinPath(root, unit));
    let bases = makeSourceNames();
    bases.push(local);
    if (project.parent != local && project.parent != root) { bases.push(project.parent); }
    if (root != local) { bases.push(root); }
    if (project.marked && name != "std" && !startsWith(name, "std.") && !startsWith(name, "library.")) {
        bases.push(joinPath(root, "library"));
    }
    let path = stringBuilder();
    let text = view(name);
    for (let i = 0; i < text.size(); i++) {
        let c = text.byteAt(i);
        if (c == 46) { c = 47; }
        if (!path.appendByte(c)) { return "invalid import"; }
    }
    let suffixes = [".e", "", ".elp"];
    for (let i = 0; i < bases.size(); i++) {
        let base = bases.getOr(i, "");
        for (let j = 0; j < len(suffixes); j++) {
            let candidate = joinPath(base, toString(path) + suffixes[j]);
            if (j == 1 && !isDirectory(candidate)) { continue; }
            if (j != 1 && !isFile(candidate)) { continue; }
            let found = resolveWithin(root, relative(root, candidate));
            if (!found.ok) { return "Package outside import root: " + name; }
            return expand(project, found.path, units);
        }
    }
    if (standard(name, units)) { return ""; }
    return "package or file not found: " + name;
}

@private func seen(names: SourceNames, unit: String) -> Bool {
    for (let i = 0; i < names.size(); i++) {
        if (names.getOr(i, "") == unit) { return true; }
    }
    return false;
}

struct Dependency { let unit: String; let origin: String; let qualifier: String; }
specialize Dependencies = std.Vector(Dependency);
// File ID zero denotes an embedded module and -1 denotes a binary unit.
struct PackageUnit { let name: String; let fileId: Int; let imports: Dependencies; }
specialize PackageGraph = std.Vector(PackageUnit);

func unitIndex(graph: PackageGraph, unit: String) -> Int {
    let missing = PackageUnit("", 0, makeDependencies());
    for (let i = 0; i < graph.size(); i++) {
        let candidate = graph.getOr(i, missing);
        if (candidate.name == unit) { return i; }
    }
    return -1;
}

@private func scanUnit(project: Project, unit: String, files: SourceFiles, graph: PackageGraph) -> String {
    if (unitIndex(graph, unit) >= 0) { return ""; }
    let imports = makeDependencies();
    let fileId = 0;
    let archive = parentPath(unit);
    let index = -1;
    if (extension(archive) == ".elp") {
        index = archiveIndex(project.archives, joinPath(project.root, archive));
    }
    if (index >= 0) {
        // External imports belong to the archive. Resolve relative to its
        // containing directory, never to the synthetic member path.
        fileId = -1;
        let archives = project.archives;
        let item = archives.getOr(index, manifestFor(""));
        let names = item.imports;
        for (let i = 0; i < names.size(); i++) {
            let name = names.getOr(i, "");
            let origin = archive + ": import/" + name + ": ";
            let targets = makeSourceNames();
            let error = lookup(project, archive, name, targets);
            if (error != "") { return origin + error; }
            for (let j = 0; j < targets.size(); j++) {
                if (!imports.push(Dependency(targets.getOr(j, ""), origin, name))) { return "too many imports"; }
            }
        }
    } else if (startsWith(unit, "@std.")) {
        if (unit == "@std.map" || unit == "@std.strings" || unit == "@std.vector") {
            if (!imports.push(Dependency("@std.records", "", ""))) { return "too many imports"; }
        }
    } else {
        let file = loadSource(joinPath(project.root, unit));
        fileId = addSource(files, file);
        if (fileId == 0) { return unit + ": cannot read source"; }
        let text = view(file.text);
        let names = makeSourceNames();
        let cursor = 0;
        while (cursor < text.size()) {
            let dep = nextImport(text, cursor);
            if (dep.start < 0) { break; }
            cursor = dep.next;
            if (isObjectImport(text, dep)) { continue; }
            if (seen(names, dep.name)) { continue; }
            if (!names.push(dep.name)) { return "too many imports"; }
            let pos = locate(file, dep.start);
            let origin = unit + ":" + toString(pos.line) + ":" + toString(pos.column) + ": ";
            if (dep.name == "") { return origin + "invalid import"; }
            let units = makeSourceNames();
            let error = lookup(project, unit, dep.name, units);
            if (error != "") { return origin + error; }
            for (let i = 0; i < units.size(); i++) {
                if (!imports.push(Dependency(units.getOr(i, ""), origin, dep.name))) { return "too many imports"; }
            }
        }
    }
    if (!graph.push(PackageUnit(unit, fileId, imports))) { return "too many sources"; }
    return "";
}

@private func visit(project: Project, unit: String, files: SourceFiles, graph: PackageGraph,
                    stack: SourceNames, order: SourceNames) -> String {
    if (seen(order, unit)) { return ""; }
    if (seen(stack, unit)) {
        let chain = "Import cycle: ";
        for (let i = 0; i < stack.size(); i++) { chain = chain + stack.getOr(i, "") + " -> "; }
        return chain + unit;
    }
    if (!stack.push(unit)) { return "too many imports"; }
    let missing = PackageUnit("", 0, makeDependencies());
    let index = unitIndex(graph, unit);
    if (index < 0) { return unit + ": missing source snapshot"; }
    let node = graph.getOr(index, missing);
    let imports = node.imports;
    let empty = Dependency("", "", "");
    for (let i = 0; i < imports.size(); i++) {
        let child = imports.getOr(i, empty);
        let error = scanUnit(project, child.unit, files, graph);
        if (error != "") { return error; }
        let problem = visit(project, child.unit, files, graph, stack, order);
        if (startsWith(problem, "Import cycle: ")) { return child.origin + problem; }
        if (problem != "") { return problem; }
    }
    stack.removeAt(stack.size() - 1);
    if (!order.push(unit)) { return "too many sources"; }
    return "";
}

func loadPackage(entry: String, files: SourceFiles, graph: PackageGraph, order: SourceNames) -> String {
    let path = canonicalPath(entry);
    if (!path.ok) { return entry + ": cannot resolve entry"; }
    let project = projectFor(path.path);
    let entries = makeSourceNames();
    let error = expand(project, path.path, entries);
    if (error != "") { return error; }
    let stack = makeSourceNames();
    for (let i = 0; i < entries.size(); i++) {
        let unit = entries.getOr(i, "");
        let failure = scanUnit(project, unit, files, graph);
        if (failure != "") { return failure; }
        let problem = visit(project, unit, files, graph, stack, order);
        if (problem != "") { return problem; }
    }
    return "";
}

// Syntax dependencies are resolved within the same project boundary as source.
func objectGrammarPath(entry: String, file: String) -> String {
    let project = projectFor(canonicalPath(entry).path);
    let bases = [parentPath(canonicalPath(file).path), project.parent, project.root];
    for (let i = 0; i < len(bases); i++) {
        let candidate = joinPath(bases[i], "library/oo.sdf3");
        if (!isFile(candidate)) { continue; }
        let found = resolveWithin(project.root, relative(project.root, candidate));
        if (found.ok) { return found.path; }
    }
    return "";
}
