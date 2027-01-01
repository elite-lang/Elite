// Publish a syntax-only function constructed in Elite. The host must be able
// to import and execute it without source text or a matching ir/ record.
import compiler.ast.Tree;
import compiler.elp.AstCodec;
import compiler.elp.Package;
import std.process;

func main() -> Int {
    let tree = astTree();
    let span = AstSpan(0, 0, 0);
    let fields = makeAstValues();
    fields.push(astText("name", "answer"));
    let name = astMake(tree, "Identifier", span, fields);
    fields.clear();
    fields.push(astText("name", "Int"));
    let ty = astMake(tree, "NamedType", span, fields);
    fields.clear();
    fields.push(astInteger("value", 41));
    let literal = astMake(tree, "IntLiteral", span, fields);
    fields.clear();
    fields.push(astChild("value", literal.id));
    let ret = astMake(tree, "ReturnStmt", span, fields);
    fields.clear();
    fields.push(astChild("statements", ret.id));
    let body = astMake(tree, "Block", span, fields);
    fields.clear();
    fields.push(astChild("name", name.id));
    fields.push(astChild("result", ty.id));
    fields.push(astChild("body", body.id));
    let decl = astMake(tree, "FunctionDecl", span, fields);
    fields.clear();
    fields.push(astChild("statements", decl.id));
    let root = astMake(tree, "Program", span, fields);
    if (root.id == 0) { return 1; }
    let path = makeAstIds();
    path.push(0);
    path.push(2);
    path.push(0);
    path.push(0);
    path.push(0);
    let changed = astReplace(tree, root.id, path, astInteger("value", 42));
    let image = ElpTree(tree, makeWireSpans(), changed.id, changed.error);
    let writer = astWriter();
    if (!encodeAst(&writer, image)) { return 2; }
    let records = makeElpRecords();
    records.push(ElpRecord("ast/answer.e", Int64(1), true, 0, writer.used));
    if (writeElp(argument(0).text, writer.bytes.state.data, records) != "") { return 3; }
    return 0;
}
