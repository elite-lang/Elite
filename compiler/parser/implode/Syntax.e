import compiler.parser.grammar;
import compiler.parser.implode.Bindings;
import compiler.parser.implode.Extensions;
import compiler.source;
import std.fs;

func loadSyntax(file: SourceFile, table: SdfTable, bindings: Bindings) -> String {
    let root = readSdf(file);
    let scope = makeScope();
    let error = registerSdf(scope, root);
    if (error == "") { error = registerImports(scope, root, parentPath(absolutePath(file.path).path)); }
    if (error == "") { error = compileSdf(scope, root, "", table); }
    if (error == "") { error = extensionBindings(bindings, scope, root, table); }
    return error;
}
