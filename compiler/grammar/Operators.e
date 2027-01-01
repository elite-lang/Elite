import std.strings;

struct OperatorBinding { let kind: String; let op: String; }
specialize OperatorBindings = std.Map(String, OperatorBinding);
specialize BoundOperators = std.Map(Int, OperatorBinding);
specialize DirectiveWords = std.Vector(String);

// Match the module-local unary and binary @ir bindings in SyntaxImports.cpp.
// Other directives belong to later stages and do not alter the parse forest.
func readOperators(bindings: OperatorBindings, owner: String, source: String) -> String {
    let bytes = view(source);
    let pos = 0;
    while (pos < bytes.size()) {
        let end = bytes.find("\n", pos);
        if (end < 0) { end = bytes.size(); }
        let line = bytes.subview(pos, end).trim();
        pos = end + 1;
        if (!line.startsWith("//")) { continue; }
        let words = makeDirectiveWords();
        while (line.size() > 0) {
            let i = 0;
            while (i < line.size() && line.byteAt(i) > 32) { i++; }
            if (i == 0) { break; }
            words.push(line.subview(0, i).toString());
            line = line.subview(i, line.size()).trim();
        }
        if (words.getOr(0, "") != "//" || words.getOr(1, "") != "@ir") { continue; }
        let kind = words.getOr(3, "");
        if (kind != "binary" && kind != "unary") { continue; }
        if (words.size() != 5) { return "invalid @ir directive"; }
        let key = owner + ":" + words.getOr(2, "");
        if (bindings.contains(key)) { return "duplicate @ir binding " + key; }
        let target = "BinaryExpr";
        if (kind == "unary") { target = "UnaryExpr"; }
        bindings.put(key, OperatorBinding(target, words.getOr(4, "")));
    }
    return "";
}
