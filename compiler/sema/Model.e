import compiler.sema.Constraints;
import compiler.sema.Shapes;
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
struct Instance { let fn: Int; let actual: TypeArgs; }
specialize Instances = std.Vector(Instance);
specialize ImportsByFile = std.Map(Int, Assigned);

// Specializations share the template AST but never share substitutions.
struct RecordLayout { let body: Int; let args: TypeArgs; }
specialize RecordLayouts = std.Map(Int, RecordLayout);
specialize Qualifiers = std.Map(String, Assigned);
struct ReflectedRule { let kind: String; let fn: Int; }
specialize ReflectedRules = std.Map(Int, ReflectedRule);

specialize CaptureLayouts = std.Map(Int, Symbols);

// Shared by overload probes and generic instances. A package qualifier
// is valid only for a direct import in the file containing the use.
struct Names {
    let functions: NodeTypes;
    let files: NodeTypes;
    let imports: TypeArgs;
}

struct Analysis {
    let captures: CaptureLayouts;
    let names: Names;
    let rules: ReflectedRules;
    let instances: Instances;
    let imports: ImportsByFile;
    let policies: Assigned;
    let tree: AstTree;
    let types: NodeTypes;
    let bindings: NodeRefs;
    let functions: Symbols;
    let records: Symbols;
    let layouts: RecordLayouts;
    let constants: Symbols;
    let issues: Issues;
}

func analysis(tree: AstTree) -> Analysis {
    return Analysis(makeCaptureLayouts(), Names(makeNodeTypes(), makeNodeTypes(), makeTypeArgs()), makeReflectedRules(), makeInstances(), makeImportsByFile(), makeAssigned(), tree, makeNodeTypes(), makeNodeRefs(), makeSymbols(), makeSymbols(), makeRecordLayouts(), makeSymbols(), makeIssues());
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

func annotation(t: AstTree, id: Int, field: String) -> String {
    return typeSyntax(t, childOf(t, id, field));
}

func typeSyntax(t: AstTree, typeId: Int) -> String {
    if (typeId == 0) { return ""; }
    let kind = kindOf(t, typeId);
    if (kind == "PointerType") {
        let base = childOf(t, typeId, "base");
        if (kindOf(t, base) == "ConstType") { return "*const " + annotation(t, base, "base"); }
        return "*" + typeSyntax(t, base);
    }
    if (kind == "ApplyType") {
        let family = textOf(t, typeId, "name");
        if (family == "Type") { return "Type"; }
        let parts = makeTypeParts();
        let node = astNode(t, typeId);
        for (let i = 0; i < node.count; i++) {
            let arg = astAt(t, typeId, i);
            if (arg.field == "arguments") { parts.push(typeSyntax(t, arg.child)); }
        }
        return appliedName(parts, family);
    }
    if (kindOf(t, typeId) == "ArrayType") {
        let element = childOf(t, typeId, "element");
        let size = childOf(t, typeId, "size");
        if (kindOf(t, size) != "IntLiteral") { return "<unsupported array type>"; }
        let length = astGet(t, size, "value");
        if (!fitsLiteral(length.number, "Int")) { return "<invalid array length>"; }
        return "[" + typeSyntax(t, element) + ";" + toString(Int(length.number)) + "]";
    }
    if (kindOf(t, typeId) != "NamedType") { return "<unsupported type>"; }
    return canonicalType(textOf(t, typeId, "name"));
}

func constraintName(t: AstTree, param: Int) -> String {
    if (annotation(t, param, "type") != "Type") { return ""; }
    let info = checkPredicate(t, param, "");
    return info.key;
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
    return hasModifier(t, id, "private");
}

func hasModifier(t: AstTree, id: Int, modifier: String) -> Bool {
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field == "modifiers" && textOf(t, item.child, "name") == modifier) { return true; }
    }
    return false;
}

func report(a: Analysis, id: Int, message: String) -> String {
    if (a.issues.size() == 0) { a.issues.push(Issue(id, message)); }
    return "";
}

func callName(t: AstTree, id: Int) -> String {
    if (kindOf(t, id) == "Identifier") { return textOf(t, id, "name"); }
    if (kindOf(t, id) != "MemberExpr") { return ""; }
    let base = callName(t, childOf(t, id, "object"));
    if (base == "") { return ""; }
    return base + "." + textOf(t, childOf(t, id, "member"), "name");
}

func registerUnit(a: Analysis, root: Int, prefix: String = "") -> Void {
    let t = a.tree;
    let node = astNode(t, root);
    for (let i = 0; i < node.count; i++) {
        let stmt = astAt(t, root, i);
        let id = stmt.child;
        let kind = kindOf(t, id);
        if (kind == "NamespaceDecl") {
            let space = declName(t, id);
            if (space != "") { space = space + "."; }
            registerUnit(a, childOf(t, id, "body"), prefix + space);
            continue;
        }
        if (kind == "StructDecl" || kind == "GenericStructDecl" || kind == "RecordSpecialization") {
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
        for (let k = 0; k < params.size(); k++) {
            let param = params.getOr(k, 0);
            if (annotation(t, param, "type") == "Type") {
                let info = checkPredicate(t, param, "");
                if (info.error != "") { report(a, id, info.error); }
            }
        }
        let name = prefix + declName(t, id);
        a.names.functions.put(id, name);
        for (let j = 0; j < a.functions.size(); j++) {
            let other = a.functions.getOr(j, 0);
            if (fileOf(t, id) != fileOf(t, other) || name != a.names.functions.getOr(other, "")) { continue; }
            let prev = parameters(t, other);
            if (prev.size() != params.size()) { continue; }
            let same = true;
            let rename = makeTypeArgs();
            for (let k = 0; k < prev.size(); k++) {
                let x = prev.getOr(k, 0);
                if (annotation(t, x, "type") == "Type") {
                    rename.put(declName(t, x), declName(t, params.getOr(k, 0)));
                }
            }
            for (let k = 0; k < prev.size(); k++) {
                let x = prev.getOr(k, 0);
                let y = params.getOr(k, 0);
                if (applyTypes(rename, annotation(t, x, "type")) != annotation(t, y, "type") ||
                    constraintName(t, x) != constraintName(t, y)) { same = false; }
            }
            if (same && rename.size() > 0) { report(a, id, "Duplicate generic signature: " + name); }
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
    let arguments: TypeArgs;
    let hints: NodeTypes;
}

// Conditional expressions may introduce constraints without guaranteeing
// their writes. Keep the same declaration IDs and isolate assignment state.
func conditionalScope(s: Scope) -> Scope {
    return Scope(s.analysis, s.unit, s.visible, s.locals, s.assigned.clone(), s.result, s.inference,
                 s.checking, s.loops, s.arguments, s.hints);
}

func substitute(s: Scope, name: String) -> String {
    return applyTypes(s.arguments, name);
}

func visibleDecl(s: Scope, id: Int) -> Bool {
    let owner = fileOf(s.analysis.tree, id);
    return owner == s.unit || (s.visible.contains(owner) && !privateDecl(s.analysis.tree, id));
}

func matchesFunction(s: Scope, fn: Int, name: String) -> Bool {
    if (!visibleDecl(s, fn)) { return false; }
    let a = s.analysis;
    let declared = a.names.functions.getOr(fn, "");
    if (name == declared) { return true; }
    let key = toString(s.unit) + ":" + toString(fileOf(a.tree, fn));
    let qualifier = a.names.imports.getOr(key, "");
    return qualifier != "" && name == qualifier + "." + declared;
}

func recordFor(s: Scope, name: String) -> Int {
    let a = s.analysis;
    for (let i = 0; i < a.records.size(); i++) {
        let id = a.records.getOr(i, 0);
        if (kindOf(a.tree, id) == "GenericStructDecl") { continue; }
        if (declName(a.tree, id) == name && visibleDecl(s, id)) { return id; }
    }
    return 0;
}

// An unqualified local family shadows imports. Never pick an arbitrary
// declaration if two directly imported modules provide the same name.
func genericRecord(s: Scope, name: String) -> Int {
    return resolveFamily(s, name, s.visible, true);
}

func resolveFamily(s: Scope, name: String, visible: Assigned, local: Bool) -> Int {
    let a = s.analysis;
    let found = 0;
    for (let i = 0; i < a.records.size(); i++) {
        let id = a.records.getOr(i, 0);
        if (kindOf(a.tree, id) != "GenericStructDecl" || declName(a.tree, id) != name) { continue; }
        let unit = fileOf(a.tree, id);
        if (local && unit == s.unit) { return id; }
        if (!visible.contains(unit)) { continue; }
        if (found == 0) { found = id; } else { found = -1; }
    }
    return found;
}

func knownType(s: Scope, name: String) -> Bool {
    return knownPattern(s, name, makeTypeArgs());
}

func knownPattern(s: Scope, name: String, variables: TypeArgs) -> Bool {
    if (variables.contains(name)) { return true; }
    let element = arrayElement(name);
    if (element != "") { return element != "Void" && knownPattern(s, element, variables); }
    let base = pointerBase(name);
    if (base != "") { return knownPattern(s, base, variables); }
    let family = familyName(name);
    let parts = typeParts(name);
    if (family != "" && family != "Fn") {
        let record = genericRecord(s, family);
        if (kindOf(s.analysis.tree, record) != "GenericStructDecl") { return false; }
        let params = parameters(s.analysis.tree, record);
        if (parts.size() != params.size()) { return false; }
    }
    if (parts.size() > 0) {
        for (let i = 0; i < parts.size(); i++) {
            let part = parts.getOr(i, "");
            if (!knownPattern(s, part, variables) || (part == "Void" && (family != "Fn" || i + 1 < parts.size()))) { return false; }
        }
        return true;
    }
    return name != "" && (scalarType(name) || recordFor(s, name) != 0);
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
    if (startsWith(dst, "*const ") && src == "*" + pointerBase(dst)) { return 1; }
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

func recordLayout(a: Analysis, id: Int) -> RecordLayout {
    return a.layouts.getOr(id, RecordLayout(childOf(a.tree, id, "body"), makeTypeArgs()));
}

func recordField(t: AstTree, layout: RecordLayout, field: Int) -> String {
    return applyTypes(layout.args, annotation(t, field, "type"));
}

// Field lookup and reflection must substitute the same template arguments.
func layoutForType(s: Scope, id: Int, owner: String) -> RecordLayout {
    let a = s.analysis;
    let t = a.tree;
    let record = recordFor(s, owner);
    let layout = recordLayout(a, record);
    let family = familyName(owner);
    if (family != "" && family != "Fn") {
        let template = genericRecord(s, family);
        if (template <= 0) { reject(s, id, "Unknown record template: " + family); return layout; }
        let params = parameters(t, template);
        let parts = typeParts(owner);
        if (params.size() != parts.size()) { reject(s, id, "Wrong type argument count: " + family); return layout; }
        let bound = makeTypeArgs();
        for (let i = 0; i < params.size(); i++) {
            bound.put(textOf(t, params.getOr(i, 0), "name"), parts.getOr(i, ""));
        }
        layout = RecordLayout(childOf(t, template, "body"), bound);
    }
    return layout;
}
