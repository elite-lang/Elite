import compiler.ast;
import std.io;
import std.strings;

func show(id: Int) -> Bool { return println(toString(id)); }
func stop(id: Int) -> Bool { return false; }

func skipLeaf(id: Int) -> Bool { return id != 1; }

func main() -> Int {
    let tree = astTree();
    let fields = makeAstValues();
    let span = AstSpan(1, 7, 8);
    fields.push(astText("name", "f"));
    let f = astMake(tree, "Identifier", span, fields).id;
    fields.clear();
    if (f != 1 || astGet(tree, f, "name").text != "f") { return 1; }
    fields.push(astChild("callee", f));
    let call = astMake(tree, "CallExpr", span, fields).id;
    fields.clear();
    fields.push(astChild("expression", call));
    let statement = astMake(tree, "ExprStmt", span, fields).id;
    fields.clear();
    fields.push(astChild("statements", statement));
    let program = astMake(tree, "Program", span, fields).id;
    if (program != 4 || !println(astPrint(tree, program))) { return 2; }

    // The two arguments refer to the same identifier. Change only the last one.
    fields.clear();
    fields.push(astChild("callee", f));
    fields.push(astChild("arguments", f));
    fields.push(astChild("arguments", f));
    let shared = astMake(tree, "CallExpr", span, fields).id;
    let path = makeAstIds();
    path.push(2);
    path.push(0);
    if (astReplace(tree, shared, path, astText("name", "f")).id != shared) { return 3; }
    let changed = astReplace(tree, shared, path, astText("name", "g")).id;
    if (changed != 7 || astNode(tree, changed).previous != shared) { return 4; }
    let g = astGet(tree, changed, "arguments", 1).child;
    if (astNode(tree, g).previous != f || astNode(tree, g).span.begin != 7) { return 5; }
    if (astGet(tree, g, "name").text != "g" || astGet(tree, changed, "arguments").child != f) { return 6; }
    if (astGet(tree, shared, "arguments", 1).child != f) { return 7; }
    if (!astWalk(tree, changed, show) || astWalk(tree, changed, stop)) { return 8; }
    if (astReplace(tree, shared, path, astInteger("name", 1)).id != 0) { return 9; }

    fields.clear();
    if (astMake(tree, "ReturnStmt", span, fields).id != 8) { return 10; }
    if (astPrint(tree, 8) != "Elite.ReturnStmt(value=none)") { return 11; }
    if (astMake(tree, "Unknown", span, fields).id != 0) { return 12; }
    if (astMake(tree, "Identifier", span, fields).error != "Identifier.name: wrong cardinality") { return 13; }
    if (astMake(tree, "Block", AstSpan(1, 9, 3), fields).id != 0) { return 14; }
    fields.push(astChild("object", f));
    if (astMake(tree, "IndexExpr", span, fields).id != 0) { return 15; }
    fields.clear();
    fields.push(astChild("value", 8));
    if (astMake(tree, "ReturnStmt", span, fields).id != 0) { return 16; }
    fields.clear();
    fields.push(astChild("value", 99));
    if (astMake(tree, "ReturnStmt", span, fields).id != 0) { return 17; }

    fields.clear();
    fields.push(astReference("symbol", "other", 17));
    if (astMake(tree, "SymbolRef", span, fields).id != 0) { return 18; }
    fields.clear();
    fields.push(astReference("symbol", "Elite.Symbol", 17));
    let sym = astMake(tree, "SymbolRef", span, fields).id;
    if (sym != 9 || astPrint(tree, sym) != "Elite.SymbolRef(symbol=Elite.Symbol#17)") { return 19; }
    fields.clear();
    fields.push(astInteger("value", -42));
    let n = astMake(tree, "IntLiteral", span, fields).id;
    if (astPrint(tree, n) != "Elite.IntLiteral(value=-42)") { return 20; }
    fields.clear();
    fields.push(astChild("name", n));
    if (astMake(tree, "VarDecl", span, fields).id != 0) { return 21; }
    fields.clear();
    fields.push(astChild("name", f));
    let decl = astMake(tree, "VarDecl", span, fields).id;
    fields.clear();
    fields.push(astChild("statements", decl));
    if (astMake(tree, "Program", span, fields).id != 12) { return 22; }
    fields.clear();
    fields.push(astChild("value", f));
    fields.push(astChild("value", g));
    if (astMake(tree, "ReturnStmt", span, fields).id != 0) { return 23; }
    fields.clear();
    fields.push(astText("other", "bad"));
    if (astMake(tree, "BreakStmt", span, fields).id != 0) { return 24; }
    if (tree.nodes.size() != 12) { return 25; }

    // Second call in access.golden, with a non-empty repeated field.
    let args = makeAstValues();
    args.push(astChild("callee", f));
    for (let i = 1; i <= 3; i++) {
        fields.clear();
        fields.push(astInteger("value", Int64(i)));
        let arg = astMake(tree, "IntLiteral", span, fields).id;
        args.push(astChild("arguments", arg));
    }
    let invocation = astMake(tree, "CallExpr", span, args).id;
    fields.clear();
    fields.push(astChild("value", invocation));
    let ret = astMake(tree, "ReturnStmt", span, fields).id;
    fields.clear();
    fields.push(astChild("statements", ret));
    let second = astMake(tree, "Program", span, fields).id;
    if (!println(astPrint(tree, second))) { return 26; }
    path.clear();
    path.push(5);
    if (astReplace(tree, shared, path, astChild("arguments", g)).error != "invalid path") { return 27; }
    path.clear();
    path.push(0);
    path.push(0);
    if (astReplace(tree, f, path, astText("name", "x")).error != "cannot descend through scalar") { return 28; }

    fields.clear();
    fields.push(astText("value", "a\nb"));
    let str = astMake(tree, "StringLiteral", span, fields).id;
    if (astPrint(tree, str) != "Elite.StringLiteral(value=\"a\\nb\")") { return 29; }
    // Exercise a path longer than the pretty-printer's recursion bound.
    let deep = f;
    path.clear();
    for (let i = 0; i < 600; i++) {
        fields.clear();
        fields.push(astText("op", "-"));
        fields.push(astChild("operand", deep));
        deep = astMake(tree, "UnaryExpr", span, fields).id;
        if (deep == 0) { return 30; }
        path.push(1);
    }
    path.push(0);
    let rewritten = astReplace(tree, deep, path, astText("name", "renamed")).id;
    if (rewritten == 0 || !astWalk(tree, rewritten, skipLeaf)) { return 31; }
    if (astWalk(tree, deep, skipLeaf) || astNode(tree, rewritten).previous != deep) { return 32; }
    return 0;
}
