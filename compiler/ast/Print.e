import compiler.ast.Tree;
import compiler.ast.Schema;
import std.strings;

@private func digits(out: std.Vector(UInt8), n: UInt64) -> Bool {
    if (n >= UInt64(10) && !digits(out, n / UInt64(10))) { return false; }
    return out.appendByte(48 + Int(n % UInt64(10)));
}

@private func quoted(out: std.Vector(UInt8), text: String, escaped: Bool) -> Bool {
    if (!out.appendByte(34)) { return false; }
    let hex = "0123456789abcdef";
    for (let i = 0; i < len(text); i++) {
        let c = Int(text[i]);
        if (escaped && c == 92) {
            i++;
            if (i >= len(text)) { return false; }
            if (Int(text[i]) == 48) { c = 0; }
            else if (Int(text[i]) != 92) { return false; }
        }
        if (c == 34 || c == 92) {
            if (!out.appendByte(92) || !out.appendByte(c)) { return false; }
        } else if (c == 10) {
            if (!out.append("\\n")) { return false; }
        } else if (c == 13) {
            if (!out.append("\\r")) { return false; }
        } else if (c == 9) {
            if (!out.append("\\t")) { return false; }
        } else if (c < 32) {
            if (!out.append("\\x") || !out.appendByte(Int(hex[c / 16])) || !out.appendByte(Int(hex[c % 16]))) { return false; }
        } else if (!out.appendByte(c)) { return false; }
    }
    return out.appendByte(34);
}

@private func printValue(out: std.Vector(UInt8), tree: AstTree, item: AstValue, depth: Int) -> Bool {
    if (item.tag == "Child") { return printNode(out, tree, item.child, depth + 1); }
    if (item.tag == "Text" || item.tag == "BinaryText") {
        return quoted(out, item.text, item.tag == "BinaryText");
    }
    if (item.tag == "Reference") {
        return out.append(item.text) && out.append("#") && digits(out, item.symbol);
    }
    if (item.number < Int64(0)) {
        return out.append("-") && digits(out, UInt64(0) - UInt64(item.number));
    }
    return digits(out, UInt64(item.number));
}

// Match AST::print, including absent optionals and empty lists.
@private func printNode(out: std.Vector(UInt8), tree: AstTree, id: Int, depth: Int) -> Bool {
    if (depth > 512) { return false; }
    let node = astNode(tree, id);
    if (node.kind == "") { return false; }
    if (!tree.extensions.contains(node.kind) && !out.append("Elite.")) { return false; }
    if (!out.append(node.kind) || !out.append("(")) { return false; }
    let rule = view(nodeSchema(tree, node.kind));
    let start = rule.find("|") + 1;
    let pos = start;
    let used = 0;
    while (pos < rule.size()) {
        let spec = astRule(rule, pos);
        if (pos != start && !out.append(", ")) { return false; }
        if (!out.append(spec.field) || !out.append("=")) { return false; }
        let list = spec.count == "*" || spec.count == "+";
        if (list && !out.append("[")) { return false; }
        let first = used;
        while (used < node.count) {
            let item = astAt(tree, id, used);
            if (item.field != spec.field) { break; }
            if (used != first && !out.append(", ")) { return false; }
            if (!printValue(out, tree, item, depth)) { return false; }
            used++;
        }
        if (list && !out.append("]")) { return false; }
        if (!list && used == first && !out.append("none")) { return false; }
        pos = spec.next;
    }
    return out.append(")");
}

func astPrint(tree: AstTree, root: Int) -> String {
    let out = std.Vector(UInt8)();
    if (!printNode(out, tree, root, 0)) { return ""; }
    return out.toString();
}
