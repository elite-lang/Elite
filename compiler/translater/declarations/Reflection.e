import compiler.ast.Tree;
import compiler.ast.Catalog;
import compiler.package.Loader;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.typesystem.constraints.Constraints;
import compiler.typesystem.types.Types;
import compiler.typesystem.inference.Shapes;
import std.strings;

// Bind at the declaring module. A caller cannot change the meaning of a
// predicate by importing another package with the same function name.
@private func resolveRule(a: Analysis, id: Int, name: String, unit: PackageUnit, graph: PackageGraph) -> Int {
    let t = a.tree;
    let found = 0;
    let imported = false;
    let empty = PackageUnit("", 0, makeDependencies());
    for (let i = 0; i < unit.imports.size(); i++) {
        let dep = unit.imports.getOr(i, Dependency("", "", ""));
        if (!startsWith(name, dep.qualifier + ".")) { continue; }
        let owner = graph.getOr(unitIndex(graph, dep.unit), empty);
        imported = true;
        for (let j = 0; j < a.functions.size(); j++) {
            let fn = a.functions.getOr(j, 0);
            if (fileOf(t, fn) != owner.fileId || privateDecl(a, fn) ||
                dep.qualifier + "." + declName(t, fn) != name) { continue; }
            if (found != 0) { report(a, id, "Ambiguous type predicate: " + name); return 0; }
            found = fn;
        }
    }
    if (!imported) { report(a, id, "Unknown package: " + name[0:view(name).find(".")]); }
    else if (found == 0) { report(a, id, "Unknown type predicate: " + name); }
    return found;
}

// Match Stage 0's appendLegacyTypeFacts. Accept a single Boolean expression
// combining comparisons of the three formal parameters with literals.
// -1 denotes an unsupported expression, so it cannot silently select fallback.
@private func factTest(t: AstTree, expr: Int, params: Symbols, ty: String) -> Int {
    let op = textOf(t, expr, "op");
    let left = childOf(t, expr, "left");
    let right = childOf(t, expr, "right");
    let matches = false;
    if (kindOf(t, expr) == "BoolLiteral") {
        let literal = astGet(t, expr, "value");
        return Int(literal.number);
    }
    if (kindOf(t, expr) != "BinaryExpr") { return -1; }
    if (op == "&&" || op == "||") {
        let x = factTest(t, left, params, ty);
        let y = factTest(t, right, params, ty);
        if (x < 0 || y < 0) { return -1; }
        if (op == "&&") { matches = x == 1 && y == 1; }
        else { matches = x == 1 || y == 1; }
    } else {
        if (kindOf(t, left) != "Identifier") { return -1; }
        let name = textOf(t, left, "name");
        if (name == declName(t, params.getOr(2, 0))) {
            if (kindOf(t, right) != "StringLiteral" || (op != "==" && op != "!=")) { return -1; }
            let spelling = ty;
            if (ty == "Int") { spelling = "Int32"; }
            if (ty == "Float") { spelling = "Float64"; }
            matches = (spelling == textOf(t, right, "value")) == (op == "==");
        } else {
            if (kindOf(t, right) != "IntLiteral") { return -1; }
            let literal = astGet(t, right, "value");
            let value = numericWidth(ty);
            if (name == declName(t, params.getOr(0, 0))) {
                if (value == 0) { value = 3; }
                else if (floating(ty)) { value = 2; }
                else if (unsignedInteger(ty)) { value = 1; }
                else { value = 0; }
            } else if (name != declName(t, params.getOr(1, 0))) { return -1; }
            let x = Int64(value);
            let y = literal.number;
            if (op == "==") { matches = x == y; }
            else if (op == "!=") { matches = x != y; }
            else if (op == "<") { matches = x < y; }
            else if (op == "<=") { matches = x <= y; }
            else if (op == ">") { matches = x > y; }
            else if (op == ">=") { matches = x >= y; }
            else { return -1; }
        }
    }
    if (matches) { return 1; }
    return 0;
}

func matchesFacts(t: AstTree, fn: Int, ty: String) -> Bool {
    let stmt = childOf(t, childOf(t, fn, "body"), "statements");
    return factTest(t, childOf(t, stmt, "value"), parameters(t, fn), ty) == 1;
}

// Bind all constraint arguments, even those skipped during evaluation.
// Never execute arbitrary imported code while trying overload candidates.
@private func bindRule(a: Analysis, id: Int, name: String, fn: Int, unit: PackageUnit, graph: PackageGraph) -> Void {
    let t = a.tree;
    let params = parameters(t, fn);
    let node = astNode(t, id);
    let first = params.getOr(0, 0);
    if (annotation(t, first, "type") != "Type") {
        if (node.count != 1 || params.size() != 3 || annotation(t, fn, "result") != "Bool" ||
            annotation(t, first, "type") != "Int" || annotation(t, params.getOr(1, 0), "type") != "Int" ||
            annotation(t, params.getOr(2, 0), "type") != "String") {
            report(a, id, "Expected " + name + "(Int, Int, String) -> Bool"); return;
        }
        let code = childOf(t, fn, "body");
        let statements = astNode(t, code);
        let ret = childOf(t, code, "statements");
        if (statements.count != 1 || kindOf(t, ret) != "ReturnStmt" ||
            factTest(t, childOf(t, ret, "value"), params, "") < 0) {
            report(a, id, "Unsupported predicate body: " + name); return;
        }
        a.rules.put(id, ReflectedRule("facts", fn));
        return;
    }
    if (!hasModifier(t, fn, "comptime") || annotation(t, fn, "result") != "Bool" ||
        annotation(t, first, "type") != "Type") { report(a, id, "Unsupported type predicate: " + name); return; }
    let last = params.getOr(params.size() - 1, 0);
    let pack = annotation(t, last, "type") == "Constraint[]";
    if ((!pack && params.size() != node.count) || (pack && node.count < params.size() - 1)) {
        report(a, id, "Wrong constraint argument count: " + name); return;
    }
    for (let i = 1; i < node.count; i++) {
        let p = params.getOr(i, last);
        let arg = astAt(t, id, i);
        let ty = annotation(t, p, "type");
        if (ty == "Constraint" || ty == "Constraint[]") {
            let checked = evaluateRule(t, arg.child, "", (n: Int, k: String, v: String) => "");
            if (checked.error != "") { report(a, id, checked.error); return; }
            bindTree(a, arg.child, unit, graph);
        } else if (ty == "String") {
            if (kindOf(t, arg.child) != "NamedType") {
                report(a, id, "Expected name for " + name + "." + declName(t, p)); return;
            }
        } else if (ty != "Type" || kindOf(t, arg.child) != "NamedType") {
            report(a, id, "Unsupported predicate argument: " + declName(t, p)); return;
        }
    }
    a.rules.put(id, ReflectedRule("body", fn));
}

@private func bindTree(a: Analysis, id: Int, unit: PackageUnit, graph: PackageGraph) -> Void {
    let t = a.tree;
    let name = textOf(t, id, "name");
    if (view(name).find(".") >= 0) {
        let fn = resolveRule(a, id, name, unit, graph);
        if (fn != 0) { bindRule(a, id, name, fn, unit, graph); }
        return;
    }
    if (kindOf(t, id) == "NamedType" && name != "Any" && name != "Never") {
        for (let i = 0; i < a.constants.size(); i++) {
            let decl = a.constants.getOr(i, 0);
            if (fileOf(t, decl) == unit.fileId && declName(t, decl) == name) {
                a.rules.put(id, ReflectedRule("domain", decl));
                return;
            }
        }
        let records = a.names.recordsByName.getOr(name, makeSymbols());
        for (let i = 0; i < records.size(); i++) {
            let record = records.getOr(i, 0);
            if (fileOf(t, record) == unit.fileId && kindOf(t, record) != "GenericStructDecl") {
                a.rules.put(id, ReflectedRule("singleton", record));
                return;
            }
        }
    }
    if (name != "Type" && name != "AllOf" && name != "AnyOf" && name != "Not") { return; }
    let node = astNode(t, id);
    for (let i = 1; i < node.count; i++) {
        let item = astAt(t, id, i);
        bindTree(a, item.child, unit, graph);
    }
}

func bindRequirements(a: Analysis, root: Int, unit: PackageUnit, graph: PackageGraph) -> Void {
    let t = a.tree;
    let node = astNode(t, root);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, root, i);
        let decl = bareDecl(t, item.child);
        if (kindOf(t, decl) == "NamespaceDecl") {
            bindRequirements(a, childOf(t, decl, "body"), unit, graph);
        }
        if (kindOf(t, decl) != "FunctionDecl") { continue; }
        let params = parameters(t, decl);
        for (let j = 0; j < params.size(); j++) {
            let p = params.getOr(j, 0);
            if (annotation(t, p, "type") == "Type") { bindTree(a, childOf(t, p, "type"), unit, graph); }
        }
    }
}

// Stage 0 treats a bare Type parameter as a generic only outside a
// metadata function. Classify records in the declaring module, before
// checking calls (including forward references).
func metadataType(s: Scope, ty: String, seen: Assigned, irOnly: Bool = false) -> Bool {
    if (ty == "IRNode" || ty == "IRFrame") { return recordFor(s, ty) == 0; }
    if (ty == "Type" || ty == "Field" || ty == "Fields") { return !irOnly; }
    let element = arrayElement(ty);
    if (element != "") { return metadataType(s, element, seen, irOnly); }
    if (scalarType(ty)) { return false; }
    let record = recordFor(s, ty);
    if (record == 0 || seen.contains(record)) { return false; }
    seen.add(record);
    let t = s.analysis.tree;
    let layout = recordLayout(s.analysis, record);
    let body = layout.body;
    let node = astNode(t, body);
    for (let i = 0; i < node.count; i++) {
        let field = astAt(t, body, i);
        if (metadataType(s, recordField(t, layout, field.child), seen, irOnly)) { return true; }
    }
    return false;
}

func classifyMetadata(s: Scope, fn: Int) -> Void {
    let a = s.analysis;
    let t = a.tree;
    let seen = makeAssigned();
    if (metadataType(s, annotation(t, fn, "result"), seen)) { a.names.metadata.add(fn); return; }
    let params = parameters(t, fn);
    for (let i = 0; i < params.size(); i++) {
        let ty = annotation(t, params.getOr(i, 0), "type");
        if (ty == "Type" && !hasModifier(t, fn, "comptime")) { continue; }
        if (metadataType(s, ty, seen)) { a.names.metadata.add(fn); return; }
    }
}

func reflectionResult(name: String) -> String {
    if (name == "fields") { return "Fields"; }
    if (name == "typeName") { return "String"; }
    if (name == "typeOf" || name == "arrayOf" || name == "recordOf" ||
        name == "typeArgument" || name == "underlyingType") { return "Type"; }
    if (name == "sizeOf" || name == "alignOf" || name == "bitWidth" ||
        name == "fieldCount" || name == "typeArgumentCount") { return "Int"; }
    if (name == "isEmptyType" || name == "isSubsetType" || name == "containsType" || name == "sameType" || name == "hasField" || name == "hasMethod" ||
        name == "isInteger" || name == "isFloat" || name == "isSigned" ||
        name == "isStruct" || name == "isUnion" || name == "isEnum" ||
        name == "isPointer" || name == "isFunction" || name == "isArray") { return "Bool"; }
    return catalogResult(name);
}

// The concrete type of a reflected constant is known only when its
// expression is evaluated. Keep that dependency local to IRNode.value.
func irProperty(owner: String, name: String) -> String {
    if (owner == "IRNode") {
        if (name == "line" || name == "column" || name == "childCount" || name == "parameterCount" || name == "argumentCount" || name == "caseCount" || name == "statementCount" || name == "cleanupCount" || name == "indexCount" || name == "fieldIndex" || name == "elementCount" || name == "arrayRank" || name == "fieldCount" || name == "bindingId") { return "Int"; }
        if (name == "name" || name == "kind" || name == "operation" || name == "test" || name == "integerText" || name == "op") { return "String"; }
        if (name == "isCall" || name == "hasBinding" || name == "hasBody" || name == "hasResult" || name == "hasType" || name == "isExpression" || name == "isPlace" || name == "writable" || name == "isConstant" || name == "hasCondition" || name == "hasElseBranch" || name == "hasInitializer" || name == "hasLower" || name == "hasUpper") { return "Bool"; }
        if (name == "type" || name == "resultType" || name == "signature") { return "Type"; }
        if (name == "arrayLength") { return "UInt64"; }
        if (name == "newFrame") { return "IRFrame"; }
        if (name == "directCallClosure") { return "[IRNode;]"; }
        if (name == "value") { return "$IRScalar"; }
        if (name == "body" || name == "result" || name == "condition" || name == "thenBranch" || name == "elseBranch" || name == "subject" || name == "expression" || name == "operand" || name == "left" || name == "right" || name == "object" || name == "target" || name == "initializer" || name == "storedValue" || name == "lower" || name == "upper" || name == "thenValue" || name == "elseValue" || name == "callee" || name == "init" || name == "step" || name == "action" || name == "pointer" || name == "place") { return "IRNode"; }
    }
    return "";
}

func irMethod(owner: String, name: String) -> String {
    if (owner == "IRNode") {
        if (name == "argument" || name == "statement" || name == "cleanup" || name == "caseBody" || name == "casePattern" || name == "parameterRef" || name == "element" || name == "index") { return "Fn(Int,IRNode)"; }
        if (name == "arrayExtent") { return "Fn(Int,UInt64)"; }
        if (name == "fieldName") { return "Fn(Int,String)"; }
        if (name == "hasField") { return "Fn(String,Bool)"; }
        if (name == "parameterId") { return "Fn(Int,Int)"; }
        if (name == "isDefaultCase") { return "Fn(Int,Bool)"; }
        if (name == "parameterType") { return "Fn(Int,Type)"; }
        if (name == "parameterName") { return "Fn(Int,String)"; }
        if (name == "sameBinding") { return "Fn(IRNode,Bool)"; }
        if (name == "materialized" || name == "fieldOf") { return "Fn(IRNode,IRNode)"; }
        if (name == "flatIndexOf" || name == "replacing") { return "Fn(IRNode,IRNode,IRNode)"; }
        if (name == "withElement") { return "Fn(Int,IRNode,IRNode)"; }
        if (name == "withElements") { return "Fn(IRFrame,IRNode)"; }
    }
    if (owner == "IRFrame") {
        if (name == "nodeCountIR") { return "Fn(Int)"; }
        if (name == "nodeAtIR") { return "Fn(Int,IRNode)"; }
        if (name == "putNodeIR") { return "Fn(Int,IRNode,IRNode)"; }
        if (name == "peekIR" || name == "resetPartsIR" || name == "appendIR") { return "Fn(IRNode,IRNode)"; }
        if (name == "initPartIR") { return "Fn(IRNode,IRNode,IRNode)"; }
    }
    return "";
}
