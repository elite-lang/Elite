import compiler.elp.Manifest;
import compiler.package.Standard;
import library.compiler.loader;
import compiler.package.Archive;
import compiler.package.Sources;
import compiler.package.Imports;
import compiler.source;
import std.fs;
import std.strings;

struct Project { let entry: String; let root: String; let parent: String; let archives: ArchiveUnits; let manifests: ElpArchives; let semantic: Bool; }

@private func projectFor(entry: String, semantic: Bool) -> Project {
    let dir = entry;
    if (!isDirectory(entry)) { dir = parentPath(entry); }
    let root = projectRoot(entry);
    if (root == dir) { return Project(entry, root, root, makeArchiveUnits(), makeElpArchives(), semantic); }
    return Project(entry, root, parentPath(dir), makeArchiveUnits(), makeElpArchives(), semantic);
}

@private func relative(root: String, path: String) -> String {
    if (root == path) { return "."; }
    let start = len(root);
    if (!endsWith(root, "/")) { start++; }
    return path[start:len(path)];
}

func lessUnit(a: String, b: String) -> Bool { return a < b; }

@private func archiveMembers(project: Project, path: String, units: SourceNames) -> String {
    let prefix = relative(project.root, path);
    let archives = project.archives;
    let first = 0;
    for (let i = 0; i < archives.size(); i++) {
        let item = archives.getOr(i, ArchiveUnit("", makeSourceNames(), makeSourceNames()));
        if (parentPath(item.name) == prefix) { units.push(item.name); }
    }
    if (units.size() == 0) {
        first = archives.size();
        let manifest = manifestFor(path);
        let problem = loadManifest(manifest);
        if (problem != "") {
            if (project.semantic) { return "invalid or unsupported binary package: " + path + ": " + problem; }
            return "invalid binary package: " + path + ": " + problem;
        }
        let manifests = project.manifests;
        if (!manifests.push(manifest)) { return "too many packages"; }
        if (!readArchive(path, prefix, archives, project.semantic)) {
            if (project.semantic) { return "invalid or unsupported binary package: " + path; }
            // Opaque payloads still expose package dependencies via the manifest.
            while (archives.size() > first) { archives.removeAt(archives.size() - 1); }
            for (let i = 0; i < manifest.members.size(); i++) {
                let member = joinPath(prefix, manifest.members.getOr(i, ""));
                if (!archives.push(ArchiveUnit(member, makeSourceNames(), makeSourceNames()))) { return "too many units"; }
            }
        }
        for (let i = first; i < archives.size(); i++) {
            let item = archives.getOr(i, ArchiveUnit("", makeSourceNames(), makeSourceNames()));
            units.push(item.name);
        }
    }
    units.sortBy(lessUnit);
    return "";
}

@private func expand(project: Project, path: String, units: SourceNames) -> String {
    if (!isDirectory(path)) {
        if (extension(path) == ".elp") { return archiveMembers(project, path, units); }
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
    if (archiveUnitIndex(project.archives, unit) >= 0) {
        let sibling = joinPath(parentPath(unit), name + ".e");
        if (archiveUnitIndex(project.archives, sibling) >= 0) {
            units.push(sibling);
            return "";
        }
        local = parentPath(local);
    }
    let file = locateImport(root, local, project.parent, name);
    if (file == "!invalid") { return "invalid import"; }
    if (file == "!outside") { return "Package outside import root: " + name; }
    if (file != "") { return expand(project, file, units); }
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
specialize Dependencies = std.SharedVector(Dependency);
// File ID zero denotes an embedded module.
struct PackageUnit { let name: String; let fileId: Int; let imports: Dependencies; }
specialize PackageGraph = std.SharedVector(PackageUnit);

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
    let index = archiveUnitIndex(project.archives, unit);
    if (index >= 0) {
        let item = project.archives.getOr(index, ArchiveUnit("", makeSourceNames(), makeSourceNames()));
        fileId = -1;
        let archive = parentPath(unit);
        let manifestId = archiveIndex(project.manifests, joinPath(project.root, archive));
        let manifest = project.manifests.getOr(manifestId, manifestFor(""));
        for (let i = 0; i < manifest.imports.size(); i++) {
            let name = manifest.imports.getOr(i, "");
            let origin = archive + ": import/" + name + ": ";
            let targets = makeSourceNames();
            let error = lookup(project, archive, name, targets);
            if (error != "") { return origin + error; }
            for (let j = 0; j < targets.size(); j++) {
                if (!imports.push(Dependency(targets.getOr(j, ""), origin, name))) { return "too many imports"; }
            }
        }
        if (project.semantic) {
            let source = std.Vector(UInt8)();
            for (let j = 0; j < item.declarations.size(); j++) {
                if (!source.append(item.declarations.getOr(j, ""))) { return "too many declarations"; }
            }
            fileId = addSource(files, indexSource(unit, source.toString()));
            if (fileId == 0) { return "too many sources"; }
        }
        for (let i = 0; i < item.imports.size(); i++) {
            let name = item.imports.getOr(i, "");
            if (!validImportName(name)) { return unit + ": invalid import"; }
            let units = makeSourceNames();
            let error = lookup(project, unit, name, units);
            if (error != "") { return unit + ": " + error; }
            for (let j = 0; j < units.size(); j++) {
                if (!imports.push(Dependency(units.getOr(j, ""), unit + ": ", name))) { return "too many imports"; }
            }
        }
    } else if (startsWith(unit, "@std.")) {
        let names = makeSourceNames();
        if (!standardImports(unit, names)) { return "too many imports"; }
        for (let i = 0; i < names.size(); i++) {
            if (!imports.push(Dependency(names.getOr(i, ""), "", ""))) { return "too many imports"; }
        }
    } else {
        let file = loadSource(joinPath(project.root, unit));
        fileId = addSource(files, file);
        if (fileId == 0) { return unit + ": cannot read source"; }
        let text = view(file.text);
        let names = makeSourceNames();
        let packages = makeSourceImports();
        let bad = scanImports(text, packages, makeSyntaxSites(), project.entry, file.path, project.semantic);
        if (bad >= 0) {
            let at = locate(file, bad);
            return unit + ":" + toString(at.line) + ":" + toString(at.column) + ": invalid import";
        }
        for (let j = 0; j < packages.size(); j++) {
            let dep = packages.getOr(j, SourceImport("", 0, false));
            if (seen(names, dep.name)) { continue; }
            let qualifier = dep.name;
            if (dep.local) {
                // A later file-level import supersedes a block-only one.
                let global = false;
                for (let k = j + 1; k < packages.size(); k++) {
                    let other = packages.getOr(k, SourceImport("", 0, false));
                    if (other.name == dep.name && !other.local) { global = true; break; }
                }
                if (global) { continue; }
                qualifier = "$block:" + dep.name;
            }
            if (!names.push(dep.name)) { return "too many imports"; }
            let pos = locate(file, dep.start);
            let origin = unit + ":" + toString(pos.line) + ":" + toString(pos.column) + ": ";
            let units = makeSourceNames();
            let error = lookup(project, unit, dep.name, units);
            if (error != "") { return origin + error; }
            for (let i = 0; i < units.size(); i++) {
                if (!imports.push(Dependency(units.getOr(i, ""), origin, qualifier))) { return "too many imports"; }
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

func loadPackage(entry: String, files: SourceFiles, graph: PackageGraph, order: SourceNames, semantic: Bool = false) -> String {
    let path = canonicalPath(entry);
    if (!path.ok) { return entry + ": cannot resolve entry"; }
    let project = projectFor(path.path, semantic);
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

// A compile-time branch can introduce a dependency after the lexical pass.
func loadSelectedImport(entry: String, owner: String, path: String, files: SourceFiles,
                        graph: PackageGraph, order: SourceNames) -> String {
    let project = projectFor(canonicalPath(entry).path, true);
    let units = makeSourceNames();
    let error = lookup(project, owner, path, units);
    if (error != "") { return owner + ": " + error; }
    let index = unitIndex(graph, owner);
    let unit = graph.getOr(index, PackageUnit("", 0, makeDependencies()));
    let stack = makeSourceNames();
    stack.push(owner);
    for (let i = 0; i < units.size(); i++) {
        let target = units.getOr(i, "");
        if (target == owner) { return "Import cycle: " + owner; }
        let failure = scanUnit(project, target, files, graph);
        if (failure != "") { return failure; }
        let problem = visit(project, target, files, graph, stack, order);
        if (problem != "") { return problem; }
        let imports = unit.imports;
        imports.push(Dependency(target, owner + ": ", path));
    }
    return "";
}
