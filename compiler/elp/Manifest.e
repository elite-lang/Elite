import compiler.elp.Package;
import compiler.elp.Binary;
import compiler.package.Sources;
import compiler.package.Imports;
import std.strings;

// Only metadata survives loading. A mixed IR/AST module has one virtual name.
struct ElpManifest { let path: String; let members: SourceNames; let imports: SourceNames; }
specialize ElpArchives = std.SharedVector(ElpManifest);

func manifestFor(path: String) -> ElpManifest {
    return ElpManifest(path, makeSourceNames(), makeSourceNames());
}

func archiveIndex(archives: ElpArchives, path: String) -> Int {
    let empty = manifestFor("");
    for (let i = 0; i < archives.size(); i++) {
        let item = archives.getOr(i, empty);
        if (item.path == path) { return i; }
    }
    return -1;
}

@private func unitName(name: String) -> Bool {
    if (len(name) <= 2 || !endsWith(name, ".e")) { return false; }
    let text = view(name);
    for (let i = 0; i < text.size(); i++) {
        if (text.byteAt(i) == 47 || text.byteAt(i) == 92) { return false; }
    }
    return true;
}

func loadManifest(item: ElpManifest) -> String {
    let pkg = readElp(item.path);
    if (pkg.error != "") { return pkg.error; }
    let records = pkg.records;
    let names = makeSourceNames();
    let imports = item.imports;
    for (let i = 0; i < records.size(); i++) {
        let row = records.getOr(i, emptyRecord());
        let key = row.key;
        let ir = startsWith(key, "ir/");
        let ast = startsWith(key, "ast/");
        let dep = startsWith(key, "import/");
        if (startsWith(key, "grammar/") && !unitName(key[8:len(key)])) { return "invalid syntax unit name"; }
        let known = ir || ast || dep || startsWith(key, "grammar/") || key == "semantic/ownership";
        if (!known && !row.required) { continue; }
        if (!known || row.version != Int64(1)) {
            return "unsupported record " + key + " version " + wordText(row.version);
        }
        if (ir || ast) {
            let start = 4;
            if (ir) { start = 3; }
            let name = key[start:len(key)];
            if (!unitName(name) || (ir && row.length == 0)) { return "invalid unit " + name; }
            if (!names.push(name)) { return "too many units"; }
        }
        if (dep) {
            let name = key[7:len(key)];
            if (!validImportName(name)) { return "invalid import " + name; }
            if (!imports.push(name)) { return "too many imports"; }
        }
    }
    names.sortBy(keyBefore);
    let members = item.members;
    let previous = "";
    for (let i = 0; i < names.size(); i++) {
        let name = names.getOr(i, "");
        if (name != previous && !members.push(name)) { return "too many units"; }
        previous = name;
    }
    if (members.size() == 0) { return "empty package"; }
    return "";
}
