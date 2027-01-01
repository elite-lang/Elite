import compiler.grammar;
import compiler.implode.Bindings;
import compiler.implode.Extensions;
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

func loadObjectSyntax(base: SourceFile, path: String, table: SdfTable, bindings: Bindings) -> String {
    if (path == "") { return "missing library/oo.sdf3"; }
    let scope = makeScope();
    let root = readSdf(loadSource(path));
    let error = registerSdf(scope, root);
    if (error == "" && root.name != "library.oo") { return "expected module library.oo"; }
    if (error == "") { error = registerSdf(scope, readSdf(base)); }
    if (error == "") { error = compileSdf(scope, root, "Program", table); }
    if (error == "") { error = extensionBindings(bindings, scope, root, table); }
    return error;
}
