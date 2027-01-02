import compiler.ast.Tree;
import compiler.elp.Package;
import compiler.elp.AstCodec;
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

// Decode in isolation, then rebase child IDs into the consumer's tree.
// Wire ranges describe the unavailable provider source, not the caller.
@private func importRules(tree: AstTree, image: ElpTree) -> AstResult {
    if (image.error != "") { return AstResult(0, image.error); }
    if (astNode(image.tree, image.root).kind != "Program") { return AstResult(0, "expected rule program"); }
    let offset = tree.nodes.size();
    for (let id = 1; id <= image.tree.nodes.size(); id++) {
        let node = astNode(image.tree, id);
        let fields = makeAstValues();
        for (let j = 0; j < node.count; j++) {
            let field = astAt(image.tree, id, j);
            if (field.child > 0) { field.child += offset; }
            fields.push(field);
        }
        let made = astMake(tree, node.kind, AstSpan(0, 0, 0), fields);
        if (made.error != "") { return made; }
    }
    return AstResult(offset + image.root, "");
}

@private func archiveSyntax(active: SyntaxExtensions, tree: AstTree, path: String, name: String) -> String {
    let pkg = readElp(path);
    if (pkg.error != "") { return pkg.error; }
    let grammar = "";
    let rules = emptyRecord();
    for (let i = 0; i < pkg.records.size(); i++) {
        let row = pkg.records.getOr(i, emptyRecord());
        if (row.key == "ast/rules.e") { rules = row; }
        else if (startsWith(row.key, "grammar/")) {
            if (grammar != "" || row.length == 0) { return "expected one nonempty grammar"; }
            let text = stringBuilder();
            for (let j = 0; j < row.length; j++) {
                if (!text.appendByte(Int(pkg.bytes.state.data[row.offset + j]))) { return "invalid grammar"; }
            }
            grammar = text.toString();
        } else if (row.key != "ir/rules.e" && !startsWith(row.key, "ast/") && !startsWith(row.key, "ir/")) {
            if (row.required) { return "unsupported syntax dependency: " + row.key; }
            continue;
        }
        if (row.version != Int64(1)) { return "unsupported syntax record version: " + row.key; }
    }
    if (grammar == "" || rules.key == "") { return "expected grammar and ast/rules.e"; }
    let result = importRules(tree, decodeAst(pkg, rules));
    if (result.error != "") { return result.error; }
    insertSyntax(active, SyntaxExtension(name, grammar, "", result.id, "", 30));
    return "";
}

func registerSyntax(active: SyntaxExtensions, tree: AstTree, name: String, entry: String, file: String) -> String {
    if (lookupSyntax(active, name).name != "") { return ""; }
    if (name == variantGrammarName()) {
        insertSyntax(active, SyntaxExtension(name, variantGrammar(), variantRules(), 0, "", 10));
    } else if (name == objectGrammarName()) {
        insertSyntax(active, SyntaxExtension(name, objectGrammar(), "", 0, name + ".views", 15));
    } else if (name == resultGrammarName()) {
        insertSyntax(active, SyntaxExtension(name, resultGrammar(), resultRules(), 0, "", 20));
    } else {
        let root = projectRoot(canonicalPath(entry).path);
        let path = locateImport(root, parentPath(canonicalPath(file).path), root, name);
        if (!endsWith(path, ".elp")) { return "unsupported syntax module: " + name; }
        return archiveSyntax(active, tree, path, name);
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
