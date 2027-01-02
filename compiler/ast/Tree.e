import compiler.ast.Schema;
import std.strings;

// Node IDs are one-based and local to an append-only tree. Zero means absent.
struct AstSpan { let file: Int; let begin: Int; let end: Int; }
struct AstNode {
    let kind: String;
    let category: String;
    let span: AstSpan;
    let first: Int;
    let count: Int;
    let previous: Int;
}

struct AstValue {
    let field: String;
    let tag: String;
    let text: String;
    let number: Int64;
    let child: Int;
    let symbol: UInt64;
}

specialize AstNodes = std.Vector(AstNode);
specialize AstValues = std.Vector(AstValue);
// Generated nodes share the invoking production's range. Rewrites inherit
// provenance through previous, independently of symbol references.
struct AstOrigin {
    let moduleName: String;
    let start: Int;
    let end: Int;
    let constructor: String;
    let generated: Bool;
}
specialize AstOrigins = std.Map(Int, AstOrigin);
specialize AstExtensions = std.Map(String, String);
specialize ResolvedTypes = std.Map(Int, String);
struct AstTree {
    let resolved: ResolvedTypes;
    let nodes: AstNodes;
    let values: AstValues;
    let origins: AstOrigins;
    let extensions: AstExtensions;
}
struct AstResult { let id: Int; let error: String; }

func astTree() -> AstTree { return AstTree(makeResolvedTypes(), makeAstNodes(), makeAstValues(), makeAstOrigins(), makeAstExtensions()); }
func astText(field: String, text: String) -> AstValue {
    return AstValue(field, "Text", text, 0, 0, 0);
}
func astInteger(field: String, number: Int64) -> AstValue {
    return AstValue(field, "Integer", "", number, 0, 0);
}
func astReference(field: String, domain: String, symbol: UInt64) -> AstValue {
    return AstValue(field, "Reference", domain, 0, 0, symbol);
}
func astChild(field: String, id: Int) -> AstValue {
    return AstValue(field, "Child", "", 0, id, 0);
}

func astNode(tree: AstTree, id: Int) -> AstNode {
    let missing = AstNode("", "", AstSpan(0, 0, 0), 0, 0, 0);
    if (id <= 0) { return missing; }
    return tree.nodes.getOr(id - 1, missing);
}

func astOrigin(tree: AstTree, id: Int) -> AstOrigin {
    let missing = AstOrigin("", 0, 0, "", false);
    let current = id;
    while (current > 0) {
        if (tree.origins.contains(current)) { return tree.origins.getOr(current, missing); }
        let n = astNode(tree, current);
        current = n.previous;
    }
    return missing;
}

func nodeSchema(tree: AstTree, kind: String) -> String {
    if (tree.extensions.contains(kind)) { return tree.extensions.getOr(kind, ""); }
    return astSchema(kind);
}

func astAt(tree: AstTree, id: Int, index: Int) -> AstValue {
    let node = astNode(tree, id);
    let missing = AstValue("", "", "", 0, 0, 0);
    if (index < 0 || index >= node.count) { return missing; }
    return tree.values.getOr(node.first + index, missing);
}

func astGet(tree: AstTree, id: Int, field: String, occurrence: Int = 0) -> AstValue {
    let node = astNode(tree, id);
    let seen = 0;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(tree, id, i);
        if (item.field == field) {
            if (seen == occurrence) { return item; }
            seen++;
        }
    }
    return AstValue("", "", "", 0, 0, 0);
}

@private func acceptsValue(tree: AstTree, target: String, item: AstValue) -> Bool {
    if (target == "Text" && item.tag == "BinaryText") { return true; }
    if (target == "Text" || target == "Integer") { return item.tag == target; }
    if (target == "Reference") {
        return item.tag == "Reference" && item.text == "Elite.Symbol";
    }
    if (item.tag != "Child") { return false; }
    let node = astNode(tree, item.child);
    if (node.kind == "") { return false; }
    return target == "Syntax" || node.kind == target || node.category == target ||
           (target == "Stmt" && node.category == "Decl");
}

struct AstRule { let field: String; let target: String; let count: String; let next: Int; }

func astRule(rule: StringView, pos: Int) -> AstRule {
    let colon = rule.find(":", pos);
    let stop = rule.find("|", pos);
    return AstRule(rule.subview(pos, colon).toString(), rule.subview(colon + 1, stop - 1).toString(),
                   rule.subview(stop - 1, stop).toString(), stop + 1);
}

// The generated schema is ordered. Empty optional/list fields consume no values.
@private func validateFields(tree: AstTree, rule: StringView, start: Int, fields: AstValues) -> String {
    let used = 0;
    let pos = start;
    let missing = astText("", "");
    while (pos < rule.size()) {
        let spec = astRule(rule, pos);
        let key = spec.field;
        let target = spec.target;
        let count = spec.count;
        let first = used;
        while (used < fields.size()) {
            let item = fields.getOr(used, missing);
            if (item.field != key) { break; }
            if (!acceptsValue(tree, target, item)) { return key + ": expected " + target; }
            used++;
        }
        if ((used == first && (count == "!" || count == "+")) ||
            (used > first + 1 && (count == "!" || count == "?"))) {
            return key + ": wrong cardinality";
        }
        pos = spec.next;
    }
    if (used != fields.size()) { return fields.getOr(used, missing).field + ": unexpected field"; }
    return "";
}

@private func storeNode(tree: AstTree, kind: String, span: AstSpan, fields: AstValues, previous: Int) -> AstResult {
    if (span.file < 0 || span.begin < 0 || span.end < span.begin) {
        return AstResult(0, "invalid source range");
    }
    let rule = view(nodeSchema(tree, kind));
    if (rule.size() == 0) { return AstResult(0, "unknown kind: " + kind); }
    let split = rule.find("|");
    let error = validateFields(tree, rule, split + 1, fields);
    if (error != "") { return AstResult(0, kind + "." + error); }

    // Snapshot the input length. Roll back the value segment if the
    // backing vector cannot grow; no ID is visible until both appends succeed.
    let first = tree.values.size();
    let count = fields.size();
    let complete = true;
    for (let i = 0; i < count; i++) {
        if (!tree.values.push(fields.getOr(i, astText("", "")))) {
            complete = false;
            break;
        }
    }
    let node = AstNode(kind, rule.subview(0, split).toString(), span, first, count, previous);
    if (!complete || !tree.nodes.push(node)) {
        while (tree.values.size() > first) { tree.values.removeAt(tree.values.size() - 1); }
        return AstResult(0, "AST capacity exceeded");
    }
    return AstResult(tree.nodes.size(), "");
}

func astMake(tree: AstTree, kind: String, span: AstSpan, fields: AstValues) -> AstResult {
    return storeNode(tree, kind, span, fields, 0);
}

specialize AstIds = std.Vector(Int);

// Walk occurrences, including repeated uses of the same node. Only child
// edges participate: references and rewrite history are not syntax.
func astWalk(tree: AstTree, root: Int, visit: Fn(Int, Bool)) -> Bool {
    if (astNode(tree, root).kind == "") { return false; }
    let stack = makeAstIds();
    stack.push(root);
    while (stack.size() > 0) {
        let last = stack.size() - 1;
        let id = stack.getOr(last, 0);
        stack.removeAt(last);
        if (!visit(id)) { return false; }
        let node = astNode(tree, id);
        for (let i = node.count; i > 0; i--) {
            let item = astAt(tree, id, i - 1);
            if (item.tag == "Child" && !stack.push(item.child)) { return false; }
        }
    }
    return true;
}

// Each path element is a zero-based value index (including scalar fields).
// Rebuild only the selected occurrence, even if its subtree is shared.
func astReplace(tree: AstTree, root: Int, path: AstIds, replacement: AstValue) -> AstResult {
    if (path.size() == 0) { return AstResult(0, "empty path"); }
    let parents = makeAstIds();
    let id = root;
    for (let i = 0; i < path.size(); i++) {
        let item = astAt(tree, id, path.getOr(i, -1));
        if (item.tag == "") { return AstResult(0, "invalid path"); }
        if (i + 1 < path.size() && item.tag != "Child") {
            return AstResult(0, "cannot descend through scalar");
        }
        if (!parents.push(id)) { return AstResult(0, "path too long"); }
        id = item.child;
    }
    let fields = makeAstValues();
    let next = replacement;
    for (let depth = path.size(); depth > 0; depth--) {
        let parent = parents.getOr(depth - 1, 0);
        let node = astNode(tree, parent);
        let index = path.getOr(depth - 1, -1);
        let old = astAt(tree, parent, index);
        if (depth < path.size()) { next = astChild(old.field, id); }
        if (next.field != old.field) { return AstResult(0, "field mismatch"); }
        if (next.tag == old.tag && next.child == old.child && next.text == old.text &&
            next.number == old.number && next.symbol == old.symbol) { return AstResult(root, ""); }
        fields.clear();
        for (let j = 0; j < node.count; j++) {
            let value = astAt(tree, parent, j);
            if (j == index) { value = next; }
            if (!fields.push(value)) { return AstResult(0, "too many fields"); }
        }
        let changed = storeNode(tree, node.kind, node.span, fields, parent);
        if (changed.id == 0) { return changed; }
        id = changed.id;
    }
    return AstResult(id, "");
}

// Validate a new field list while retaining the source and rewrite chain.
func astRebuild(tree: AstTree, id: Int, fields: AstValues) -> AstResult {
    let node = astNode(tree, id);
    return storeNode(tree, node.kind, node.span, fields, id);
}
