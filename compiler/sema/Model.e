import compiler.ast.Tree;
import compiler.sema.Types;
import std.strings;

specialize NodeTypes = std.Map(Int, String);
specialize NodeRefs = std.Map(Int, Int);
specialize Symbols = std.Vector(Int);
specialize Assigned = std.Set(Int);
struct Issue { let node: Int; let message: String; }
specialize Issues = std.Vector(Issue);

// IDs refer to one shared AST arena. Bindings map each use to a declaration,
// including the selected overload, without modifying the source tree.
struct Instance { let fn: Int; let actual: String; }
specialize Instances = std.Vector(Instance);
specialize ImportsByFile = std.Map(Int, Assigned);

struct Analysis {
    let instances: Instances;
    let imports: ImportsByFile;
    let policies: Assigned;
    let tree: AstTree;
    let types: NodeTypes;
    let bindings: NodeRefs;
    let functions: Symbols;
    let records: Symbols;
    let constants: Symbols;
    let issues: Issues;
}

func analysis(tree: AstTree) -> Analysis {
    return Analysis(makeInstances(), makeImportsByFile(), makeAssigned(), tree, makeNodeTypes(), makeNodeRefs(), makeSymbols(), makeSymbols(), makeSymbols(), makeIssues());
}

func childOf(t: AstTree, id: Int, field: String) -> Int {
    let value = astGet(t, id, field);
    return value.child;
}

func textOf(t: AstTree, id: Int, field: String) -> String {
    let value = astGet(t, id, field);
    return value.text;
}

func kindOf(t: AstTree, id: Int) -> String {
    let node = astNode(t, id);
    return node.kind;
}

func fileOf(t: AstTree, id: Int) -> Int {
    let node = astNode(t, id);
    return node.span.file;
}

func declName(t: AstTree, id: Int) -> String {
    return textOf(t, childOf(t, id, "name"), "name");
}

func arrayElement(name: String) -> String {
    if (!startsWith(name, "[")) { return ""; }
    let end = view(name).find(";");
    if (end < 2) { return ""; }
    return name[1:end];
}

func annotation(t: AstTree, id: Int, field: String) -> String {
    let typeId = childOf(t, id, field);
    if (typeId == 0) { return ""; }
    if (kindOf(t, typeId) == "ArrayType") {
        let element = childOf(t, typeId, "element");
        let size = childOf(t, typeId, "size");
        if (kindOf(t, element) != "NamedType" || kindOf(t, size) != "IntLiteral") { return "<unsupported array type>"; }
        let length = astGet(t, size, "value");
        if (!fitsLiteral(length.number, "Int")) { return "<invalid array length>"; }
        return "[" + canonicalType(textOf(t, element, "name")) + ";" + toString(Int(length.number)) + "]";
    }
    if (kindOf(t, typeId) == "ApplyType" && textOf(t, typeId, "name") == "Type") { return "Type"; }
    if (kindOf(t, typeId) != "NamedType") { return "<unsupported type>"; }
    return canonicalType(textOf(t, typeId, "name"));
}

func constraintName(t: AstTree, param: Int) -> String {
    let ty = childOf(t, param, "type");
    if (kindOf(t, ty) == "NamedType") { return ""; }
    let node = astNode(t, ty);
    if (node.count != 2) { return "<unsupported constraint>"; }
    return textOf(t, childOf(t, ty, "arguments"), "name");
}

func parameters(t: AstTree, id: Int) -> Symbols {
    let ids = makeSymbols();
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field == "parameters") { ids.push(item.child); }
    }
    return ids;
}

func privateDecl(t: AstTree, id: Int) -> Bool {
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field == "modifiers" && textOf(t, item.child, "name") == "private") { return true; }
    }
    return false;
}

func report(a: Analysis, id: Int, message: String) -> String {
    if (a.issues.size() == 0) { a.issues.push(Issue(id, message)); }
    return "";
}

func registerUnit(a: Analysis, root: Int) -> Void {
    let t = a.tree;
    let node = astNode(t, root);
    for (let i = 0; i < node.count; i++) {
        let stmt = astAt(t, root, i);
        let id = stmt.child;
        let kind = kindOf(t, id);
        if (kind == "StructDecl") {
            for (let j = 0; j < a.records.size(); j++) {
                let other = a.records.getOr(j, 0);
                if (fileOf(t, id) == fileOf(t, other) && declName(t, id) == declName(t, other)) {
                    report(a, id, "Duplicate type: " + declName(t, id));
                }
            }
            a.records.push(id);
        }
        if (kind == "ConstDecl") { a.constants.push(id); }
        if (kind != "FunctionDecl") { continue; }
        let params = parameters(t, id);
        let name = declName(t, id);
        for (let j = 0; j < a.functions.size(); j++) {
            let other = a.functions.getOr(j, 0);
            if (fileOf(t, id) != fileOf(t, other) || name != declName(t, other)) { continue; }
            let prev = parameters(t, other);
            if (prev.size() != params.size()) { continue; }
            let same = true;
            for (let k = 0; k < prev.size(); k++) {
                let x = prev.getOr(k, 0);
                let y = params.getOr(k, 0);
                if (annotation(t, x, "type") != annotation(t, y, "type") ||
                    constraintName(t, x) != constraintName(t, y)) { same = false; }
            }
            if (same) { report(a, childOf(t, id, "name"), "Duplicate overload: " + name); }
        }
        a.functions.push(id);
        a.types.put(id, annotation(t, id, "result"));
    }
}

struct Scope {
    let analysis: Analysis;
    let unit: Int;
    let visible: Assigned;
    let locals: Symbols;
    let assigned: Assigned;
    let result: String;
    let inference: Bool;
    let checking: Bool;
    let loops: Int;
    let generic: String;
    let actual: String;
}

// Conditional expressions may introduce constraints without guaranteeing
// their writes. Keep the same declaration IDs and isolate assignment state.
func conditionalScope(s: Scope) -> Scope {
    return Scope(s.analysis, s.unit, s.visible, s.locals, s.assigned.clone(), s.result, s.inference,
                 s.checking, s.loops, s.generic, s.actual);
}

func substitute(s: Scope, name: String) -> String {
    if (s.generic != "" && name == s.generic) { return s.actual; }
    return name;
}

func visibleDecl(s: Scope, id: Int) -> Bool {
    let owner = fileOf(s.analysis.tree, id);
    return owner == s.unit || (s.visible.contains(owner) && !privateDecl(s.analysis.tree, id));
}

func recordFor(s: Scope, name: String) -> Int {
    let a = s.analysis;
    for (let i = 0; i < a.records.size(); i++) {
        let id = a.records.getOr(i, 0);
        if (declName(a.tree, id) == name && visibleDecl(s, id)) { return id; }
    }
    return 0;
}

func knownType(s: Scope, name: String) -> Bool {
    let element = arrayElement(name);
    if (element != "") { return element != "Void" && (scalarType(element) || recordFor(s, element) != 0); }
    return name != "" && (scalarType(name) || name == s.generic || recordFor(s, name) != 0);
}

func reject(s: Scope, id: Int, message: String) -> String {
    if (s.checking) { return report(s.analysis, id, message); }
    return "";
}

func localId(s: Scope, name: String, start: Int) -> Int {
    for (let i = s.locals.size() - 1; i >= start; i--) {
        let id = s.locals.getOr(i, 0);
        if (declName(s.analysis.tree, id) == name) { return id; }
    }
    return 0;
}

func declareLocal(s: Scope, start: Int, id: Int, typeName: String, ready: Bool) -> Void {
    let a = s.analysis;
    let name = declName(a.tree, id);
    if (localId(s, name, start) != 0) { reject(s, childOf(a.tree, id, "name"), "Duplicate variable: " + name); }
    s.locals.push(id);
    if (typeName != "") { a.types.put(id, typeName); }
    if (ready) { s.assigned.add(id); }
}

func argumentCost(s: Scope, id: Int, src: String, dst: String) -> Int {
    if (src == dst) { return 0; }
    let t = s.analysis.tree;
    if (kindOf(t, id) == "IntLiteral") {
        let v = astGet(t, id, "value");
        if (fitsLiteral(v.number, dst)) { return 1; }
    }
    if (kindOf(t, id) == "UnaryExpr" && textOf(t, id, "op") == "-" && startsWith(dst, "Int")) {
        let operand = childOf(t, id, "operand");
        if (kindOf(t, operand) == "IntLiteral") {
            let magnitude = astGet(t, operand, "value");
            if (fitsLiteral(magnitude.number - Int64(1), dst)) { return 1; }
        }
    }
    return conversion(src, dst, s.inference);
}

func requireType(s: Scope, id: Int, src: String, dst: String, message: String) -> Void {
    if (!s.checking || src == "" || dst == "") { return; }
    if (argumentCost(s, id, src, dst) < 0) {
        if (kindOf(s.analysis.tree, id) == "IntLiteral" && numericWidth(dst) > 0 && !floating(dst)) {
            reject(s, id, "Integer literal out of range");
        } else if (s.inference && numericWidth(src) > 0 && numericWidth(dst) > 0) {
            reject(s, id, "No implicit conversion from " + src + " to " + dst);
        } else { reject(s, id, message + ": expected " + dst + ", got " + src); }
    }
}
