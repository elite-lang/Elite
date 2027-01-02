import compiler.ir.typed.Model;
import compiler.typesystem.constraints.Constraints;
import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;
import compiler.typesystem.types.Types;
import std.strings;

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

// Built-in inference rules are checked so callers can resolve operatorToken
// and friends. They are compile-time policy, not part of a user Typed IR dump.
func inferencePolicyFunction(a: Analysis, id: Int) -> Bool {
    let unit = a.names.files.getOr(fileOf(a.tree, id), "");
    return endsWith(unit, "inference/rules.e");
}

func declName(t: AstTree, id: Int) -> String {
    return textOf(t, childOf(t, id, "name"), "name");
}

func annotation(t: AstTree, id: Int, field: String) -> String {
    return typeSyntax(t, childOf(t, id, field));
}

func signatureType(a: Analysis, id: Int, field: String) -> String {
    let syntax = childOf(a.tree, id, field);
    // Slice(T) parameters borrow the same read-only view produced by view().
    if (kindOf(a.tree, id) == "Parameter" && kindOf(a.tree, syntax) == "ApplyType" &&
        textOf(a.tree, syntax, "name") == "Slice") {
        let parts = typeParts(typeSyntax(a.tree, syntax));
        if (parts.size() == 1) { return "[]const " + parts.getOr(0, ""); }
    }
    if (a.types.contains(syntax)) { return a.types.getOr(syntax, ""); }
    return typeSyntax(a.tree, syntax);
}

// Keep intermediates in Int64 and narrow only after checking the Int range.
// Bindings are populated by expression checking for local array annotations.
func constantInt(t: AstTree, id: Int, refs: NodeRefs, types: NodeTypeTable) -> ParsedInt {
    return foldInt(t, id, refs, types, makeNodeRefs(), 0);
}

@private func foldInt(t: AstTree, id: Int, refs: NodeRefs, types: NodeTypeTable, cache: NodeRefs, depth: Int) -> ParsedInt {
    let unknown = ParsedInt(false, 0);
    if (depth > 64) { return unknown; }
    let kind = kindOf(t, id);
    if (kind == "IntLiteral") {
        let lit = astGet(t, id, "value");
        if (fitsLiteral(lit.number, "Int")) { return ParsedInt(true, Int(lit.number)); }
    }
    if (kind == "Identifier") {
        let decl = refs.getOr(id, 0);
        if (kindOf(t, decl) == "ConstDecl") {
            if (cache.contains(decl)) { return ParsedInt(true, cache.getOr(decl, 0)); }
            let result = foldInt(t, childOf(t, decl, "initializer"), refs, types, cache, depth + 1);
            if (result.ok) { cache.put(decl, result.value); }
            return result;
        }
    }
    if (kind == "CallExpr" && textOf(t, childOf(t, id, "callee"), "name") == "len") {
        let arg = childOf(t, id, "arguments");
        if (kindOf(t, arg) != "ListNode" && kindOf(t, refs.getOr(arg, 0)) != "ConstDecl") { return unknown; }
        let ty = types.getOr(arg, "");
        if (arrayElement(ty) != "" && !heapArray(ty)) {
            return ParsedInt(true, fixedLength(arrayShape(ty)));
        }
    }
    if (kind == "UnaryExpr" && textOf(t, id, "op") == "-") {
        let x = foldInt(t, childOf(t, id, "operand"), refs, types, cache, depth + 1);
        if (x.ok && x.value >= -2147483647) { return ParsedInt(true, -x.value); }
    }
    if (kind != "BinaryExpr") { return unknown; }
    let lhs = foldInt(t, childOf(t, id, "left"), refs, types, cache, depth + 1);
    if (!lhs.ok) { return unknown; }
    let rhs = foldInt(t, childOf(t, id, "right"), refs, types, cache, depth + 1);
    if (!rhs.ok) { return unknown; }
    let a = Int64(lhs.value);
    let b = Int64(rhs.value);
    let op = textOf(t, id, "op");
    let value = Int64(0);
    if (op == "+") { value = a + b; }
    else if (op == "-") { value = a - b; }
    else if (op == "*") { value = a * b; }
    else if (op == "&") { value = a & b; }
    else if (op == "|") { value = a | b; }
    else if (op == "^") { value = a ^ b; }
    else if (op == "<<" && rhs.value >= 0 && rhs.value < 32) { value = a << b; }
    else if (op == ">>" && rhs.value >= 0 && rhs.value < 32) { value = a >> b; }
    else if (op == "/" && b != Int64(0)) { value = a / b; }
    else if (op == "%" && b != Int64(0)) { value = a % b; }
    else { return unknown; }
    let limit = Int64(2147483647);
    if (value > limit || value < -limit - Int64(1)) { return unknown; }
    return ParsedInt(true, Int(value));
}

func arraySyntax(t: AstTree, id: Int, refs: NodeRefs, types: NodeTypeTable) -> String {
    let element = childOf(t, id, "element");
    let base = "";
    if (kindOf(t, element) == "ArrayType" || kindOf(t, element) == "RectArrayType") {
        base = arraySyntax(t, element, refs, types);
    } else { base = typeSyntax(t, element); }
    let node = astNode(t, id);
    let shape = "";
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field == "element") { continue; }
        let n = constantInt(t, item.child, refs, types);
        if (!n.ok || n.value < 0) { return "<invalid array length>"; }
        if (shape != "") { shape = shape + ","; }
        shape = shape + toString(n.value);
    }
    if (shape != "" && fixedLength(shape) < 0) { return "<invalid array length>"; }
    return "[" + base + ";" + shape + "]";
}

func typeSyntax(t: AstTree, typeId: Int) -> String {
    if (typeId == 0) { return ""; }
    if (t.resolved.contains(typeId)) { return t.resolved.getOr(typeId, ""); }
    let kind = kindOf(t, typeId);
    if (kind == "ConstType") { return typeSyntax(t, childOf(t, typeId, "base")); }
    if (kind == "PointerType") {
        let base = childOf(t, typeId, "base");
        if (kindOf(t, base) == "ConstType") { return "*const " + typeSyntax(t, childOf(t, base, "base")); }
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
    if (kind == "ArrayType" || kind == "RectArrayType") {
        return arraySyntax(t, typeId, makeNodeRefs(), makeNodeTypeTable());
    }
    if (kind == "RefType" || kind == "ConstType") { return typeSyntax(t, childOf(t, typeId, "base")); }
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

func bareDecl(t: AstTree, id: Int) -> Int {
    if (kindOf(t, id) == "VisibleDecl") { return childOf(t, id, "declaration"); }
    return id;
}

func privateDecl(a: Analysis, id: Int) -> Bool {
    if (a.names.hidden.contains(id)) { return true; }
    let t = a.tree;
    if (kindOf(t, id) == "VisibleDecl") {
        return textOf(t, childOf(t, id, "modifier"), "name") == "private";
    }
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

// Canonical type text loses symbolic extents. Compare the formal slots
// they refer to so renaming a length does not create another overload.
@private func extentSlot(t: AstTree, params: Symbols, index: Int) -> Int {
    let pattern = childOf(t, params.getOr(index, 0), "type");
    if (kindOf(t, pattern) != "ArrayType") { return -1; }
    let extent = childOf(t, pattern, "size");
    if (kindOf(t, extent) != "Identifier") { return -1; }
    let key = textOf(t, extent, "name");
    for (let i = 0; i < index; i++) {
        let p = params.getOr(i, 0);
        if (annotation(t, p, "type") == "Int" && declName(t, p) == key) { return i; }
    }
    return -1;
}

func registerUnit(a: Analysis, root: Int, prefix: String = "") -> Void {
    let t = a.tree;
    let node = astNode(t, root);
    for (let i = 0; i < node.count; i++) {
        let stmt = astAt(t, root, i);
        let raw = stmt.child;
        let id = bareDecl(t, raw);
        let kind = kindOf(t, id);
        if (kindOf(t, raw) == "VisibleDecl" && textOf(t, childOf(t, raw, "modifier"), "name") == "private") {
            a.names.hidden.add(id);
        } else if (hasModifier(t, id, "private")) {
            a.names.hidden.add(id);
        }
        if (kind == "NamespaceDecl") {
            let space = declName(t, id);
            if (space != "") { space = space + "."; }
            registerUnit(a, childOf(t, id, "body"), prefix + space);
            continue;
        }
        if (objectKind(kind) || kind == "EnumDecl" || kind == "UnionDecl" || kind == "StructDecl" || kind == "GenericStructDecl" || kind == "RecordSpecialization") {
            for (let j = 0; j < a.records.size(); j++) {
                let other = a.records.getOr(j, 0);
                if (fileOf(t, id) == fileOf(t, other) && declName(t, id) == declName(t, other)) {
                    if (objectKind(kind)) { report(a, id, "Duplicate OO type: " + declName(t, id)); }
                    else { report(a, id, "Duplicate type: " + declName(t, id)); }
                }
            }
            a.records.push(id);
            rememberRecord(a, id);
        }
        if (kind == "ConstDecl" || kind == "VarDecl") { a.constants.push(id); }
        if (kind == "LifecycleDecl") { a.lives.push(id); }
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
        rememberFunction(a, id, name);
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
                if (same && rename.size() > 0 && hasModifier(t, id, "comptime") && hasModifier(t, other, "comptime") &&
                    extentSlot(t, prev, k) != extentSlot(t, params, k)) { same = false; }
            }
            if (same && rename.size() > 0) { report(a, id, "Duplicate generic signature: " + name); }
            if (same) { report(a, childOf(t, id, "name"), "Duplicate overload: " + name); }
        }
        a.functions.push(id);
        noteType(a, id, annotation(t, id, "result"));
    }
}

// Branches share only the jumps of their innermost enclosing loop.
specialize JumpStates = std.SharedVector(Assigned);
struct LoopPaths {
    let active: Bool;
    let exits: JumpStates;
    let repeats: JumpStates;
}

func loopPaths(active: Bool) -> LoopPaths {
    return LoopPaths(active, makeJumpStates(), makeJumpStates());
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
    let loops: LoopPaths;
    let arguments: TypeArgs;
    let hints: NodeTypes;
}

// Negative assignment IDs represent individual cells. Rectangular and
// linear subscripts meet at the same row-major offset.
func elementId(a: Analysis, decl: Int, offset: Int) -> Int {
    let key = toString(decl) + ":" + toString(offset);
    let old = a.cells.getOr(key, 0);
    if (old != 0) { return old; }
    let value = -1 - a.cells.size();
    a.cells.put(key, value);
    return value;
}

func trackedLength(ty: String) -> Int {
    if (arrayElement(ty) == "" || heapArray(ty) || arrayElement(arrayElement(ty)) != "") { return 0; }
    let n = fixedLength(arrayShape(ty));
    if (n > 1024) { return 0; }
    return n;
}

// Use a separate assignment slot for each field, then reuse array cell
// offsets underneath that slot. The declaration itself denotes a complete value.
func fieldSlot(a: Analysis, decl: Int, field: Int) -> Int {
    return elementId(a, decl, -field);
}

func joinAssigned(s: Scope, decl: Int, yes: Assigned, no: Assigned, thenStops: Bool, elseStops: Bool) -> Void {
    let left = thenStops || yes.contains(decl);
    let right = elseStops || no.contains(decl);
    if (left && right) { s.assigned.add(decl); return; }
    let ty = s.analysis.types.getOr(decl, "");
    let n = trackedLength(ty);
    if (n == 0 && !scalarType(ty)) {
        let a = s.analysis;
        let body = childOf(a.tree, recordFor(s, ty), "body");
        let fields = astNode(a.tree, body);
        for (let j = 0; j < fields.count; j++) {
            let field = astAt(a.tree, body, j).child;
            let slot = fieldSlot(a, decl, field);
            let l = left || yes.contains(slot);
            let r = right || no.contains(slot);
            if (l && r) { s.assigned.add(slot); continue; }
            let count = trackedLength(annotation(a.tree, field, "type"));
            for (let k = 0; k < count; k++) {
                let key = elementId(a, slot, k);
                if ((l || yes.contains(key)) && (r || no.contains(key))) { s.assigned.add(key); }
            }
        }
    }
    for (let i = 0; i < n; i++) {
        let cell = elementId(s.analysis, decl, i);
        if ((left || yes.contains(cell)) && (right || no.contains(cell))) { s.assigned.add(cell); }
    }
}

func conditionalScope(s: Scope) -> Scope {
    return Scope(s.analysis, s.unit, s.visible, s.locals, s.assigned.clone(), s.result, s.inference,
                 s.checking, s.loops, s.arguments, s.hints);
}

func substitute(s: Scope, name: String) -> String {
    return applyTypes(s.arguments, name);
}

func visibleDecl(s: Scope, id: Int) -> Bool {
    let owner = fileOf(s.analysis.tree, id);
    if (owner == s.unit) { return true; }
    if (privateDecl(s.analysis, id)) { return false; }
    if (s.visible.contains(owner)) { return true; }
    // Only identifiers bound inside the importing block carry a generated
    // namespace symbol. Ordinary declarations never leak through this edge.
    return startsWith(declName(s.analysis.tree, id), "$ns") &&
        s.analysis.names.imports.contains("$block:" + toString(s.unit) + ":" + toString(owner));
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

@private func appendIndexed(index: FunctionIndex, name: String, id: Int) -> Void {
    let list = index.getOr(name, makeSymbols());
    if (!index.contains(name)) { index.put(name, list); }
    list.push(id);
}

// Keep declaration order so overload ties stay stable after the name index.
func rememberFunction(a: Analysis, id: Int, name: String) -> Void {
    a.names.functions.put(id, name);
    a.names.ranks.put(id, a.names.ranks.size());
    a.names.lifeIndex.clear();
    appendIndexed(a.names.overloads, name, id);
    let leaf = declName(a.tree, id);
    if (leaf != name) { appendIndexed(a.names.leaves, leaf, id); }
    else { appendIndexed(a.names.leaves, name, id); }
}

@private func indexedFunctions(index: FunctionIndex, name: String) -> Symbols {
    return index.getOr(name, makeSymbols());
}

@private func considerFunction(found: Symbols, seen: Assigned, id: Int) -> Void {
    if (id == 0 || seen.contains(id)) { return; }
    seen.add(id);
    found.push(id);
}

@private func sortFunctions(a: Analysis, ids: Symbols) -> Void {
    for (let i = 1; i < ids.size(); i++) {
        let j = i;
        while (j > 0 && a.names.ranks.getOr(ids.getOr(j, 0), 0) < a.names.ranks.getOr(ids.getOr(j - 1, 0), 0)) {
            let left = ids.getOr(j - 1, 0);
            ids.set(j - 1, ids.getOr(j, 0));
            ids.set(j, left);
            j--;
        }
    }
}

func namedFunctions(a: Analysis, name: String) -> Symbols {
    let found = makeSymbols();
    let seen = makeAssigned();
    let declared = indexedFunctions(a.names.overloads, name);
    for (let i = 0; i < declared.size(); i++) { considerFunction(found, seen, declared.getOr(i, 0)); }
    let leaves = indexedFunctions(a.names.leaves, name);
    for (let i = 0; i < leaves.size(); i++) { considerFunction(found, seen, leaves.getOr(i, 0)); }
    sortFunctions(a, found);
    return found;
}

func matchingFunctions(s: Scope, name: String) -> Symbols {
    let a = s.analysis;
    let found = makeSymbols();
    let seen = makeAssigned();
    let declared = indexedFunctions(a.names.overloads, name);
    for (let i = 0; i < declared.size(); i++) {
        let fn = declared.getOr(i, 0);
        if (matchesFunction(s, fn, name)) { considerFunction(found, seen, fn); }
    }
    let qualifiers = a.names.importQualifiers.getOr(s.unit, makeQualifierList());
    for (let i = 0; i < qualifiers.size(); i++) {
        let qualifier = qualifiers.getOr(i, "");
        if (qualifier == "" || !startsWith(name, qualifier + ".")) { continue; }
        let suffix = name[len(qualifier) + 1:len(name)];
        let imported = indexedFunctions(a.names.overloads, suffix);
        for (let j = 0; j < imported.size(); j++) {
            let fn = imported.getOr(j, 0);
            if (matchesFunction(s, fn, name)) { considerFunction(found, seen, fn); }
        }
    }
    sortFunctions(a, found);
    return found;
}

func rememberRecord(a: Analysis, id: Int) -> Void {
    appendIndexed(a.names.recordsByName, declName(a.tree, id), id);
}

func recordFor(s: Scope, name: String) -> Int {
    let a = s.analysis;
    let candidates = indexedFunctions(a.names.recordsByName, name);
    for (let i = 0; i < candidates.size(); i++) {
        let id = candidates.getOr(i, 0);
        if (kindOf(a.tree, id) == "GenericStructDecl") { continue; }
        if (declName(a.tree, id) == name && visibleDecl(s, id)) { return id; }
    }
    return 0;
}

// A value can carry a record type whose declaration lives in a dependency of
// an imported module. Field layout follows that type even when the name itself
// is not in the current import list.
func loadedRecord(s: Scope, name: String) -> Int {
    let found = recordFor(s, name);
    if (found != 0) { return found; }
    let a = s.analysis;
    let candidates = indexedFunctions(a.names.recordsByName, name);
    for (let i = 0; i < candidates.size(); i++) {
        let id = candidates.getOr(i, 0);
        if (kindOf(a.tree, id) == "GenericStructDecl") { continue; }
        if (declName(a.tree, id) != name) { continue; }
        if (found != 0) { return 0; }
        found = id;
    }
    return found;
}

func borrowMode(t: AstTree, typeId: Int) -> String {
    if (kindOf(t, typeId) == "ConstType") { return borrowMode(t, childOf(t, typeId, "base")); }
    if (kindOf(t, typeId) != "RefType") { return ""; }
    return textOf(t, typeId, "mode");
}

func simpleType(t: AstTree, typeId: Int) -> Bool {
    if (kindOf(t, typeId) == "ConstType") { return simpleType(t, childOf(t, typeId, "base")); }
    return kindOf(t, typeId) == "NamedType" || kindOf(t, typeId) == "RefType";
}

func mentionsName(t: AstTree, id: Int, name: String) -> Bool {
    if (id == 0) { return false; }
    if (kindOf(t, id) == "Identifier" && textOf(t, id, "name") == name) { return true; }
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.child != 0 && mentionsName(t, item.child, name)) { return true; }
    }
    return false;
}

func overloadCount(a: Analysis, fn: Int) -> Int {
    let name = declName(a.tree, fn);
    let unit = fileOf(a.tree, fn);
    let n = 0;
    let candidates = namedFunctions(a, name);
    for (let i = 0; i < candidates.size(); i++) {
        let other = candidates.getOr(i, 0);
        if (clonedFunction(a, other)) { continue; }
        if (fileOf(a.tree, other) == unit && declName(a.tree, other) == name) { n++; }
    }
    return n;
}

// Stage 0 keeps one shared body when a unique function has a single
// unconstrained Type binder and every value slot is a simple named type.
func runtimeGeneric(a: Analysis, fn: Int) -> Bool {
    let t = a.tree;
    if (a.names.metadata.contains(fn) || overloadCount(a, fn) > 1) { return false; }
    let params = parameters(t, fn);
    if (params.size() == 0) { return false; }
    let first = params.getOr(0, 0);
    if (annotation(t, first, "type") != "Type" || constraintName(t, first) != "") { return false; }
    if (hasModifier(t, first, "comptime") || hasModifier(t, fn, "comptime")) { return false; }
    if (!simpleType(t, childOf(t, fn, "result"))) { return false; }
    let key = declName(t, first);
    let used = annotation(t, fn, "result") == key;
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        if (hasModifier(t, param, "comptime")) { return false; }
        if (i == 0) { continue; }
        if (annotation(t, param, "type") == "Type" || !simpleType(t, childOf(t, param, "type"))) { return false; }
        if (annotation(t, param, "type") == key) { used = true; }
    }
    if (!used && !mentionsName(t, childOf(t, fn, "body"), key)) { return false; }
    return true;
}

func identityArgs(a: Analysis, fn: Int) -> TypeArgs {
    let args = makeTypeArgs();
    let params = parameters(a.tree, fn);
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        if (annotation(a.tree, param, "type") == "Type") {
            let key = declName(a.tree, param);
            args.put(key, key);
        }
    }
    return args;
}

func clonedFunction(a: Analysis, fn: Int) -> Bool {
    for (let i = 0; i < a.clones.size(); i++) {
        if (a.clones.getOr(i, 0) == fn) { return true; }
    }
    return false;
}

func genericFunction(a: Analysis, fn: Int) -> Bool {
    let params = parameters(a.tree, fn);
    for (let i = 0; i < params.size(); i++) {
        if (annotation(a.tree, params.getOr(i, 0), "type") == "Type" && !a.names.metadata.contains(fn)) { return true; }
    }
    return false;
}

func ownsUnit(a: Analysis, unit: Int) -> Bool {
    return a.owners.contains(unit);
}

// An unqualified local family shadows imports. Never pick an arbitrary
// declaration if two directly imported modules provide the same name.
func genericRecord(s: Scope, name: String) -> Int {
    let split = rfind(name, ".");
    if (split > 0) {
        let qualifier = name[0:split];
        let visible = makeAssigned();
        for (let i = 0; i < s.visible.size(); i++) {
            let unit = s.visible.getOr(i, 0);
            let key = toString(s.unit) + ":" + toString(unit);
            if (s.analysis.names.imports.getOr(key, "") == qualifier) { visible.add(unit); }
        }
        return resolveFamily(s, name[split + 1:len(name)], visible, false);
    }
    return resolveFamily(s, name, s.visible, true);
}

func resolveFamily(s: Scope, name: String, visible: Assigned, local: Bool) -> Int {
    let a = s.analysis;
    let found = 0;
    let candidates = indexedFunctions(a.names.recordsByName, name);
    for (let i = 0; i < candidates.size(); i++) {
        let id = candidates.getOr(i, 0);
        if (kindOf(a.tree, id) != "GenericStructDecl" || declName(a.tree, id) != name) { continue; }
        let unit = fileOf(a.tree, id);
        if (local && unit == s.unit) { return id; }
        if (!visible.contains(unit)) { continue; }
        if (found == 0) { found = id; } else { found = -1; }
    }
    return found;
}

func knownType(s: Scope, name: String) -> Bool {
    return knownPattern(s, name, s.arguments);
}

func knownPattern(s: Scope, name: String, variables: TypeArgs) -> Bool {
    if (name == "IRNode" || name == "IRFrame" || name == "Type" || name == "Field" || name == "Fields" || variables.contains(name)) { return true; }
    for (let i = 0; i < variables.size(); i++) {
        if (variables.getOr(variables.keyOr(i, ""), "") == name) { return true; }
    }
    let element = arrayElement(name);
    if (element != "") { return element != "Void" && knownPattern(s, element, variables); }
    let base = pointerBase(name);
    if (base != "") { return knownPattern(s, base, variables); }
    let family = familyName(name);
    let parts = typeParts(name);
    if (family == "CFn") {
        if (parts.size() == 0 || appliedName(parts, "CFn") != name) { return false; }
        for (let i = 0; i < parts.size(); i++) {
            let part = parts.getOr(i, "");
            if (part == "Void") {
                if (i + 1 < parts.size()) { return false; }
                continue;
            }
            if (!knownPattern(s, part, variables)) { return false; }
        }
        return true;
    }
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
        if (!objectKind(kindOf(s.analysis.tree, id)) && declName(s.analysis.tree, id) == name) { return id; }
    }
    return 0;
}

func declareLocal(s: Scope, start: Int, id: Int, typeName: String, ready: Bool) -> Void {
    let a = s.analysis;
    let name = declName(a.tree, id);
    let previous = localId(s, name, start);
    if (previous != 0 && s.checking && a.issues.size() == 0) {
        if (kindOf(a.tree, id) == "Parameter") {
            reject(s, childOf(a.tree, id, "name"), "Duplicate parameter: " + name);
            a.issues.push(Issue(childOf(a.tree, previous, "name"), "first declared here"));
        } else { reject(s, childOf(a.tree, id, "name"), "Duplicate variable: " + name); }
    }
    s.locals.push(id);
    if (typeName != "") { noteType(a, id, typeName); }
    if (ready) { s.assigned.add(id); }
}

func argumentCost(s: Scope, id: Int, src: String, dst: String) -> Int {
    if (src == dst) { return 0; }
    if (familyName(src) != "" && familyName(dst) != "" && familyName(src) != familyName(dst)) {
        let family = genericRecord(s, familyName(src));
        if (family > 0 && family == genericRecord(s, familyName(dst)) &&
            appliedName(typeParts(src), familyName(dst)) == dst) { return 0; }
    }
    if (src == "$IRScalar" && scalarType(dst) && dst != "Void") { return 1; }
    if (startsWith(src, "$template") && startsWith(dst, "$template")) {
        let key = s.analysis.names.imports.getOr("template:" + src, "");
        // Prefer methods emitted alongside the local specialization.
        if (key != "" && key == s.analysis.names.imports.getOr("template:" + dst, "")) { return 1; }
    }
    let owner = recordFor(s, src);
    if (objectKind(kindOf(s.analysis.tree, owner)) && projectsTo(s.analysis, owner, recordFor(s, dst))) { return 1; }
    if (startsWith(dst, "*const ") && src == "*" + pointerBase(dst)) { return 1; }
    let t = s.analysis.tree;
    let site = id;
    if (kindOf(t, site) == "NamedArg") { site = childOf(t, site, "value"); }
    if (kindOf(t, site) == "UnaryExpr") {
        let op = textOf(t, site, "op");
        if (op == "mut ref" && dst == "*" + src) { return 1; }
        if (op == "ref" && dst == "*const " + src) { return 1; }
    }
    if (kindOf(t, site) == "IntLiteral") {
        let v = astGet(t, site, "value");
        if (fitsLiteral(v.number, dst)) { return 1; }
    }
    if (kindOf(t, site) == "UnaryExpr" && textOf(t, site, "op") == "-" && startsWith(dst, "Int")) {
        let operand = childOf(t, site, "operand");
        if (kindOf(t, operand) == "IntLiteral") {
            let magnitude = astGet(t, operand, "value");
            if (fitsLiteral(magnitude.number - Int64(1), dst)) { return 1; }
        }
    }
    return conversion(src, dst, s.inference);
}

// The first issue is the error. Further entries are notes, with node 0
// denoting context that has no separate source location.
func typeMismatch(s: Scope, id: Int, message: String, dst: String, src: String) -> String {
    if (s.checking && s.analysis.issues.size() == 0) {
        reject(s, id, message);
        s.analysis.issues.push(Issue(0, "expected " + dst + ", found " + src));
    }
    return "";
}

func requireType(s: Scope, id: Int, src: String, dst: String, message: String) -> Void {
    if (!s.checking || src == "" || dst == "") { return; }
    if (argumentCost(s, id, src, dst) < 0) {
        if (kindOf(s.analysis.tree, id) == "IntLiteral" && numericWidth(dst) > 0 && !floating(dst)) {
            reject(s, id, "Integer literal out of range");
        } else if (s.inference && numericWidth(src) > 0 && numericWidth(dst) > 0) {
            reject(s, id, "No implicit conversion from " + src + " to " + dst);
        } else { typeMismatch(s, id, message, dst, src); }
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
    let record = loadedRecord(s, owner);
    let layout = recordLayout(a, record);
    let family = familyName(owner);
    if (family != "" && family != "Fn") {
        let template = genericRecord(s, family);
        // A caller can supply a generic record to an imported function.
        // Resolve its layout without adding the name to the callee's scope.
        if (template == 0) {
            for (let i = 0; i < s.arguments.size(); i++) {
                if (s.arguments.getOr(s.arguments.keyOr(i, ""), "") != owner) { continue; }
                let candidates = indexedFunctions(a.names.recordsByName, family);
                for (let j = 0; j < candidates.size(); j++) {
                    let candidate = candidates.getOr(j, 0);
                    if (kindOf(t, candidate) != "GenericStructDecl") { continue; }
                    if (template != 0) { template = -1; break; }
                    template = candidate;
                }
                break;
            }
        }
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

func objectKind(kind: String) -> Bool {
    return kind == "OOClassDecl" || kind == "OOInterfaceDecl";
}

func parentOf(a: Analysis, owner: Int) -> Int {
    return a.bindings.getOr(childOf(a.tree, owner, "parent"), 0);
}

func projectsTo(a: Analysis, source: Int, target: Int) -> Bool {
    if (target == 0) { return false; }
    let owner = source;
    while (owner != 0) {
        if (owner == target) { return true; }
        let node = astNode(a.tree, owner);
        for (let i = 0; i < node.count; i++) {
            let item = astAt(a.tree, owner, i);
            if (item.field == "contracts" && a.bindings.getOr(item.child, 0) == target) { return true; }
        }
        owner = parentOf(a, owner);
    }
    return false;
}

func objectMember(a: Analysis, owner: Int, name: String) -> Int {
    let current = owner;
    while (current != 0) {
        let body = childOf(a.tree, current, "body");
        let node = astNode(a.tree, body);
        for (let i = 0; i < node.count; i++) {
            let item = astAt(a.tree, body, i);
            if (declName(a.tree, item.child) == name) { return item.child; }
        }
        current = parentOf(a, current);
    }
    return 0;
}

func objectFields(a: Analysis, owner: Int) -> Symbols {
    let chain = makeSymbols();
    let current = owner;
    while (current != 0) {
        chain.push(current);
        current = parentOf(a, current);
    }
    let fields = makeSymbols();
    for (let i = chain.size() - 1; i >= 0; i--) {
        let body = childOf(a.tree, chain.getOr(i, 0), "body");
        let node = astNode(a.tree, body);
        for (let j = 0; j < node.count; j++) {
            let item = astAt(a.tree, body, j);
            if (kindOf(a.tree, item.child) == "VarDecl") { fields.push(item.child); }
        }
    }
    return fields;
}

// Align positional and named constructor arguments with the inherited layout.
// Zero slots denote fields whose initializer supplies the value.
func constructorValues(a: Analysis, call: Int, fields: Symbols) -> Symbols {
    let t = a.tree;
    let values = makeSymbols();
    for (let i = 0; i < fields.size(); i++) { values.push(0); }
    let node = astNode(t, call);
    let positional = 0;
    let named = false;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, call, i);
        if (item.field != "arguments") { continue; }
        let arg = item.child;
        let slot = positional;
        if (kindOf(t, arg) == "NamedArg") {
            named = true;
            let name = textOf(t, arg, "name");
            slot = 0;
            while (slot < fields.size() && declName(t, fields.getOr(slot, 0)) != name) { slot++; }
            arg = childOf(t, arg, "value");
        } else {
            if (named) { return makeSymbols(); }
            positional++;
        }
        if (values.getOr(slot, -1) != 0) { return makeSymbols(); }
        values.set(slot, arg);
    }
    return values;
}

func methodSignature(s: Scope, ty: String, name: String) -> String {
    let a = s.analysis;
    let t = a.tree;
    let owner = recordFor(s, ty);
    if (!objectKind(kindOf(t, owner))) { return ""; }
    let method = objectMember(a, owner, name);
    if (kindOf(t, method) != "FunctionDecl") { return ""; }
    let parts = makeTypeParts();
    let params = parameters(t, method);
    for (let i = 0; i < params.size(); i++) { parts.push(annotation(t, params.getOr(i, 0), "type")); }
    parts.push(annotation(t, method, "result"));
    return appliedName(parts, "Fn");
}

func hasObjects(a: Analysis) -> Bool {
    for (let i = 0; i < a.records.size(); i++) {
        if (objectKind(kindOf(a.tree, a.records.getOr(i, 0)))) { return true; }
    }
    return false;
}
