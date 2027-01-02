import std.fs;

specialize SourceNames = std.SharedVector(String);

// listDirectory returns sorted names. Only direct regular files belong to
// this package. Leave import resolution and recursion to the package loader.
func collectSources(root: String, names: SourceNames) -> Bool {
    let files = listDirectory(root);
    if (!files.ok) { return false; }
    for (let i = 0; i < files.size(); i++) {
        let name = files.entryName(i);
        let suffix = extension(name);
        if (suffix != ".e") { continue; }
        let info = fileInfo(joinPath(root, name), false);
        if (!info.ok) { return false; }
        if (!info.regular) { continue; }
        let resolved = resolveWithin(root, name);
        if (!resolved.ok || !names.push(name)) { return false; }
    }
    return true;
}
