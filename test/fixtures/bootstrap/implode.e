import compiler.ast;
import compiler.parser.grammar;
import compiler.parser.grammar.Reader;
import compiler.parser.grammar.Validate;
import compiler.parser.sglr;
import compiler.parser.implode;
import compiler.source;
import std.bitset;
import std.process;
import std.strings;

// Use the same LR table across inputs, releasing each forest and tree before
// the next iteration. Source offsets count bytes, including the UTF-8 string.
func check(lr: LR, bindings: Bindings) -> Int {
    let text = "// hi\nreturn \"中\" + 42;\n";
    let parsed = parseBytes(lr, text, 0);
    let nodes = astTree();
    let result = implode(nodes, parsed, text, 17, bindings);
    if (result.id == 0) { return 1; }
    let statement = astGet(nodes, result.id, "statements");
    let value = astGet(nodes, statement.child, "value");
    let plus = astNode(nodes, value.child);
    if (plus.kind != "BinaryExpr" || plus.span.file != 17 || plus.span.begin != 13 || plus.span.end != 23) { return 2; }
    let origin = astOrigin(nodes, value.child);
    if (origin.constructor != "Elite.ScalarArg.Add" || origin.moduleName != "Elite" ||
        origin.start >= origin.end || origin.generated) { return 3; }
    let path = makeAstIds();
    path.push(0);
    path.push(0);
    path.push(0);
    let changed = astReplace(nodes, result.id, path, astText("op", "-"));
    if (changed.id == 0) { return 4; }
    let updated = astGet(nodes, changed.id, "statements");
    let newValue = astGet(nodes, updated.child, "value");
    let previous = astOrigin(nodes, newValue.child);
    if (previous.constructor != origin.constructor || previous.start != origin.start) { return 5; }
    let original = astGet(nodes, value.child, "op");
    if (original.text != "+") { return 6; }
    return 0;
}

func main() -> Int {
    let root = readSdf(loadSource(argument(0).text));
    let scope = makeScope();
    let table = makeSdfTable();
    if (registerSdf(scope, root) != "" || compileSdf(scope, root, "", table) != "") { return 7; }
    let lr = buildLR(table, bitSet(0));
    let bindings = builtinBindings();
    let count = parseInt(argument(1).text);
    if (!count.ok || count.value <= 0) { return 8; }
    for (let i = 0; i < count.value; i++) {
        let status = check(lr, bindings);
        if (status != 0) { return status; }
    }
    let text = "struct Vec(n: Int) { let x: [Int; n]; }";
    let nodes = astTree();
    let result = implode(nodes, parseBytes(lr, text, 0), text, 3, bindings);
    if (result.id == 0) { return 9; }
    let fn = astGet(nodes, result.id, "statements");
    let origin = astOrigin(nodes, fn.child);
    if (!origin.generated || origin.constructor != "Elite.Stmt.GenericStructDecl") { return 10; }
    let invalid = parseBytes(lr, "return (1;", 1);
    let failed = implode(nodes, invalid, "return (1;", 3, bindings);
    if (failed.id != 0) { return 11; }
    return 0;
}
