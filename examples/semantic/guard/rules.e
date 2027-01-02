import semantic;

// Resolve a use through its binding, even if a different scope shadows it.
@comptime func inspect(n: Int) -> Bool {
    if (semanticText(n, "kind") != "Identifier" || semanticText(n, "type") != "Int") {
        return true;
    }
    let decl = semanticInt(n, "binding", 0);
    let fn = semanticInt(n, "function", 0);
    let parent = semanticInt(n, "parent", 0);
    return decl != 0 && semanticText(decl, "name") == "x" &&
        semanticText(fn, "name") == "main" &&
        semanticText(parent, "kind") == "ReturnStmt" &&
        semanticInt(parent, "child", 0) == n &&
        semanticInt(n, "scope", 0) == semanticInt(decl, "scope", 0) &&
        semanticInt(n, "end", 0) > semanticInt(n, "begin", 0);
}

@comptime func change(n: Int) -> Int {
    let kind = semanticText(n, "kind");
    if (kind == "IntLiteral" && semanticInt(n, "value", 0) == 1) {
        return semanticBuild("Int", 40, 0);
    }
    if (kind == "Identifier" && semanticText(n, "type") == "Int") {
        let two = semanticBuild("Int", 2, 0);
        return semanticBuild("+", n, two);
    }
    return n;
}
