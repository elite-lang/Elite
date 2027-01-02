import compiler.implode.Bindings;
import compiler.grammar.Link;
import compiler.grammar.Reader;
import compiler.grammar.Lower;
import compiler.ast.Tree;
import compiler.ast.Schema;
import compiler.source;
import std.strings;

@private func identifier(text: String) -> Bool {
    let s = view(text);
    for (let i = 0; i < s.size(); i++) {
        let c = s.byteAt(i);
        if (c == 95 || (c >= 65 && c <= 90) || (c >= 97 && c <= 122)) { continue; }
        if (i == 0 || c < 48 || c > 57) { return false; }
    }
    return s.size() > 0;
}

@private func directiveWords(line: Slice(UInt8)) -> SdfWords {
    let words = makeSdfWords();
    let i = 0;
    while (i < line.size()) {
        if (line.byteAt(i) <= 32) { i++; continue; }
        let start = i;
        // The constant in an @node directive is the rest of the line.
        if (words.size() == 5 && words.getOr(1, "") == "@node") { i = line.size(); }
        else { while (i < line.size() && line.byteAt(i) > 32) { i++; } }
        words.push(line[start:i].toString());
    }
    return words;
}

@private func scalarField(kind: String, name: String) -> Bool {
    let schema = view(astSchema(kind));
    let pos = schema.find("|") + 1;
    while (pos < schema.size()) {
        let spec = astRule(schema, pos);
        if (spec.field == name) { return spec.target == "Integer" || spec.target == "Text"; }
        pos = spec.next;
    }
    return false;
}

@private func bindDirective(b: BindingMap, owners: SdfNames, moduleName: String, w: SdfWords) -> String {
    let action = w.getOr(1, "");
    if (w.getOr(0, "") != "//" || (action != "@ir" && action != "@node")) { return ""; }
    let ctor = w.getOr(2, "");
    let kind = w.getOr(3, "");
    let target = w.getOr(4, "");
    let key = moduleName + ":" + ctor;
    let binding = bindKind("");
    if (action == "@node") {
        if (!startsWith(kind, "Elite.") || w.size() == 5) { return "invalid @node binding"; }
        let name = afterDotName(kind);
        if (kind != "Elite." + name || astSchema(name) == "") { return "unknown AST kind " + kind; }
        if (target != "" && !scalarField(name, target)) { return "invalid @node field " + target; }
        binding = bindKind(name, target, w.getOr(5, ""));
    } else {
        if (w.size() != 5 || !identifier(ctor)) { return "invalid @ir directive"; }
        key = moduleName + ":Elite.Expr." + ctor;
        if (kind == "binary") { binding = bindKind("BinaryExpr", "op", target); }
        else if (kind == "unary") { binding = bindKind("UnaryExpr", "op", target); }
        else if (!identifier(target)) { return "invalid @ir target"; }
        else if (kind == "call") { binding = bindKind("CallExpr", "", "", "", "", target); }
        else if (kind == "macro") { binding = bindKind("MacroCall", "", "", "body", "", target); }
        else if (kind == "declarations" || kind == "module") {
            key = moduleName + ":Elite.Stmt." + ctor;
            binding = bindKind("ExpansionDecl", "scope", kind, "", "", target);
        } else { return "unsupported @ir rule " + kind; }
    }
    if (!owners.contains(key)) { return "unknown AST constructor binding " + key; }
    if (b.contains(key)) { return "duplicate AST constructor binding " + key; }
    b.put(key, binding);
    return "";
}

// Only reachable modules may supply bindings, and only for their own rules.
func extensionBindings(b: Bindings, scope: SdfScope, root: SdfModule, table: SdfTable, schemaNames: Bool = false) -> String {
    let owners = makeSdfNames();
    for (let i = 0; i < table.rules.size(); i++) {
        let r = sdfRuleAt(table.rules, i);
        if (!r.lexical && !r.bracket && r.ctor != "") {
            let key = r.sort + "." + r.ctor;
            // Standalone --ast grammars may name schema constructors
            // directly. A module-local directive still takes precedence.
            if (schemaNames && !b.actions.contains(key) && astSchema(r.ctor) != "") {
                b.actions.put(key, bindKind(r.ctor));
            }
            owners.add(r.loc.moduleName + ":" + key);
            let owner = scope.modules.getOr(r.loc.moduleName, root);
            b.locations.put(key, origin(owner, r.loc.start));
        }
    }
    for (let i = 0; i < scope.modules.size(); i++) {
        let name = scope.modules.keyOr(i, "");
        if (!scope.visible.contains(root.name + ":" + name)) { continue; }
        let m = scope.modules.getOr(name, root);
        let text = view(m.file.text);
        let start = 0;
        while (start < text.size()) {
            let end = text.find("\n", start);
            if (end < 0) { end = text.size(); }
            let first = start;
            let last = end;
            while (first < last && text.byteAt(first) <= 32) { first++; }
            while (last > first && text.byteAt(last - 1) <= 32) { last--; }
            let line = text[first:last];
            if (line.startsWith("//")) {
                let error = bindDirective(b.actions, owners, name, directiveWords(line));
                if (error != "") { return origin(m, start) + ": " + error; }
            }
            start = end + 1;
        }
    }
    return "";
}
