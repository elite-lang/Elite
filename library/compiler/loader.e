import std.fs;
import std.io;
import std.strings;

func projectRoot(entry: String) -> String {
    let directory = entry;
    if (!isDirectory(entry)) { directory = parentPath(entry); }
    let base = directory;
    while (!isFile(joinPath(base, ".elite-root"))) {
        let parent = parentPath(base);
        if (parent == base) { return parentPath(directory); }
        base = parent;
    }
    return base;
}

// The host consumes each chunk before the next read. Empty files are valid.
@c func readSource(path: String, context: *Void, emit: CFn(*Void, String, Int)) -> Int {
    let file = openRead(path);
    let chunk = file.readChunk(65536);
    while (!chunk.eof) {
        if (!chunk.ok || emit(context, chunk.text) != 0) { return 1; }
        chunk = file.readChunk(65536);
    }
    if (!file.close()) { return 1; }
    return 0;
}

// listDirectory returns a sorted snapshot. Nested directories and links are not members.
@c func packageFiles(path: String, suffix: String, context: *Void, emit: CFn(*Void, String, Int)) -> Int {
    if (isFile(path) && extension(path) == suffix) { return emit(context, path); }
    let files = listDirectory(path);
    if (!files.ok) { return 1; }
    for (let i = 0; i < files.size(); i++) {
        let name = files.entryName(i);
        if (extension(name) != suffix) { continue; }
        let member = joinPath(path, name);
        let info = fileInfo(member, false);
        if (!info.ok) { return 1; }
        if (info.regular && emit(context, member) != 0) { return 1; }
    }
    return 0;
}

@private func modulePath(name: String) -> String {
    let text = view(name);
    let path = std.Vector(UInt8)();
    let first = true;
    for (let i = 0; i < text.size(); i++) {
        let c = text.byteAt(i);
        if (c == 46 && !first) {
            if (!path.appendByte(47)) { return ""; }
            first = true;
            continue;
        }
        let letter = c == 95 || (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
        if (!letter && (first || c < 48 || c > 57)) { return ""; }
        if (!path.appendByte(c)) { return ""; }
        first = false;
    }
    if (first) { return ""; }
    return path.toString();
}

@private func hasSources(path: String) -> Bool {
    let files = listDirectory(path);
    if (!files.ok) { return false; }
    for (let i = 0; i < files.size(); i++) {
        let name = files.entryName(i);
        if (extension(name) != ".e") { continue; }
        let info = fileInfo(joinPath(path, name), false);
        if (info.ok && info.regular) { return true; }
    }
    return false;
}

// Successful paths are absolute. A rejected link must stop the search.
// Nested-only directories are namespaces, so lookup continues to library/.
@private func candidate(root: String, base: String, relative: String, archive: Bool) -> String {
    let path = joinPath(base, relative);
    if (!archive && isFile(path + ".e")) { path = path + ".e"; }
    else if (!archive && isDirectory(path)) {
        if (!hasSources(path)) { return ""; }
    }
    else {
        if (!isFile(path + ".elp")) { return ""; }
        path = path + ".elp";
    }
    let resolved = canonicalPath(path);
    if (!resolved.ok) { return "!outside"; }
    if (root != "/" && resolved.path != root && !startsWith(resolved.path, root + "/")) {
        return "!outside";
    }
    return resolved.path;
}

@private func locateModule(root: String, local: String, parent: String, name: String, archive: Bool) -> String {
    let relative = modulePath(name);
    if (relative == "") { return "!invalid"; }
    let file = candidate(root, local, relative, archive);
    if (file == "" && parent != local && parent != root) {
        file = candidate(root, parent, relative, archive);
    }
    if (file == "" && root != local) { file = candidate(root, root, relative, archive); }
    if (file == "" && name != "std" && !startsWith(name, "std.") &&
        !startsWith(name, "library.") && isFile(joinPath(root, ".elite-root"))) {
        file = candidate(root, joinPath(root, "library"), relative, archive);
    }
    return file;
}

@c func locateImport(root: String, local: String, parent: String, name: String) -> String {
    return locateModule(root, local, parent, name, false);
}

// A same-named client source cannot supply a compiled syntax package.
func locateArchive(root: String, local: String, parent: String, name: String) -> String {
    return locateModule(root, local, parent, name, true);
}
