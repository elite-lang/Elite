import compiler.ir.typed.Model;
import compiler.ast.Tree;
import compiler.package.SyntaxArchive;
import compiler.source;
import compiler.parser.grammar;
import compiler.translater.VariantRules;
import compiler.translater.ResultRules;
import library.compiler.loader;
import std.fs;
import std.strings;

// One descriptor per active module per file. Embedded rules are parsed with
// the core grammar. Archive rules already carry a schema-checked syntax tree.
struct SyntaxExtension {
    let name: String;
    let grammar: String;
    let rules: String;
    let root: Int;
    let views: String;
    let priority: Int;
}
specialize SyntaxExtensions = std.Vector(SyntaxExtension);

func noExtension() -> SyntaxExtension { return SyntaxExtension("", "", "", 0, "", 0); }

func lookupSyntax(active: SyntaxExtensions, name: String) -> SyntaxExtension {
    for (let i = 0; i < active.size(); i++) {
        let item = active.getOr(i, noExtension());
        if (item.name == name) { return item; }
    }
    return noExtension();
}

func registerSyntax(active: SyntaxExtensions, a: Analysis, files: SourceFiles, name: String, entry: String, file: String) -> String {
    if (lookupSyntax(active, name).name != "") { return ""; }
    if (name == variantGrammarName()) {
        insertSyntax(active, SyntaxExtension(name, variantGrammar(), variantRules(), 0, "", 10));
    } else if (name == objectGrammarName()) {
        insertSyntax(active, SyntaxExtension(name, objectGrammar(), "", 0, name + ".views", 15));
    } else if (name == resultGrammarName()) {
        insertSyntax(active, SyntaxExtension(name, resultGrammar(), resultRules(), 0, "", 20));
    } else {
        let main = canonicalPath(entry).path;
        let root = projectRoot(main);
        let dir = main;
        if (!isDirectory(main)) { dir = parentPath(main); }
        let parent = root;
        if (dir != root) { parent = parentPath(dir); }
        let path = locateArchive(root, parentPath(canonicalPath(file).path), parent, name);
        if (!endsWith(path, ".elp")) { return "unsupported syntax module: " + name; }
        let archive = archiveSyntax(a.tree, files, a.names.imports, root, path);
        if (archive.error != "") { return archive.error; }
        insertSyntax(active, SyntaxExtension(name, archive.grammar, "", archive.program, "", 30));
    }
    return "";
}

// Stable among extensions at the same priority.
@private func insertSyntax(active: SyntaxExtensions, item: SyntaxExtension) -> Void {
    let i = active.size();
    active.push(item);
    while (i > 0) {
        let previous = active.getOr(i - 1, noExtension());
        if (previous.priority <= item.priority) { break; }
        active.set(i, previous);
        i--;
    }
    active.set(i, item);
}
