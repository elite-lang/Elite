import compiler.ir.typed.Module;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.typesystem.types.Types;
import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;
import std.strings;

@private func intern(m: TypedModule, key: String, info: TypeInfo) -> Int {
    let existing = m.keys.getOr(key, 0);
    if (existing != 0) { return existing; }
    if (!m.types.push(info)) { return 0; }
    let id = m.types.size();
    if (!m.keys.put(key, id)) { return 0; }
    return id;
}

// Resolve in the declaration's file, never in the consumer's import scope.
func resolveType(m: TypedModule, a: Analysis, site: Int, name: String) -> Int {
    let ty = canonicalType(name);
    if (fnParts(ty).size() > 0) { return intern(m, ty, TypeInfo("function", ty, 0, 0, 0, makeIRFields())); }
    if (scalarType(ty)) {
        return intern(m, ty, TypeInfo("scalar", ty, 0, 0, 0, makeIRFields()));
    }
    let base = pointerBase(ty);
    let kind = "ptr";
    let extent = 0;
    if (startsWith(ty, "*const ")) { kind = "constptr"; }
    if (base == "") {
        base = arrayElement(ty);
        if (base != "") {
            kind = "array";
            extent = fixedLength(arrayShape(ty));
        }
    }
    if (base != "") {
        let element = resolveType(m, a, site, base);
        if (element == 0) { return 0; }
        let key = kind + ":" + toString(element) + ":" + ty;
        return intern(m, key, TypeInfo(kind, ty, 0, element, extent, makeIRFields()));
    }
    let unit = fileOf(a.tree, site);
    let visible = a.imports.getOr(unit, makeAssigned());
    let scope = Scope(a, unit, visible, makeSymbols(), makeAssigned(), "", false, true, loopPaths(false), makeTypeArgs(), makeNodeTypes());
    let decl = recordFor(scope, ty);
    if (a.names.metadata.contains(decl)) {
        report(a, site, "Compile-time record used at runtime: " + ty);
        return 0;
    }
    if (decl == 0) {
        for (let i = 0; i < a.records.size(); i++) {
            let id = a.records.getOr(i, 0);
            if (kindOf(a.tree, id) != "GenericStructDecl" && declName(a.tree, id) == ty) {
                if (decl != 0) { decl = -1; break; }
                decl = id;
            }
        }
        if (decl < 0) { decl = 0; }
    }
    if (decl != 0) { return m.symbols.getOr(decl, 0); }
    // A generic declaration may feed several layouts. Intern the concrete
    // application, never overwrite the shared field declaration's type.
    let family = familyName(ty);
    if (family != "") {
        let template = genericRecord(scope, family);
        if (template > 0) {
            let key = "application:" + toString(template) + ":" + ty;
            if (m.keys.contains(key)) { return m.keys.getOr(key, 0); }
            let layout = layoutForType(scope, site, ty);
            let fields = makeIRFields();
            let result = intern(m, key, TypeInfo("record", ty, template, 0, 0, fields));
            let body = astNode(a.tree, layout.body);
            for (let i = 0; i < body.count; i++) {
                let item = astAt(a.tree, layout.body, i);
                let fieldType = resolveType(m, a, site, recordField(a.tree, layout, item.child));
                if (fieldType == 0 || !fields.push(IRField(item.child, declName(a.tree, item.child), fieldType))) { return 0; }
            }
            return result;
        }
    }
    report(a, site, "Unsupported Typed IR type: " + ty);
    return 0;
}

@private func checkSize(m: TypedModule, a: Analysis, id: Int, state: TypeIndex) -> Bool {
    let info = typeAt(m, id);
    if (info.kind == "array") { return checkSize(m, a, info.element, state); }
    if (info.kind != "record" || state.getOr(id, 0) == 2) { return true; }
    if (state.getOr(id, 0) == 1) {
        report(a, info.decl, "Recursive by-value record: " + info.name);
        return false;
    }
    state.put(id, 1);
    for (let i = 0; i < info.fields.size(); i++) {
        let f = info.fields.getOr(i, IRField(0, "", 0));
        if (!checkSize(m, a, f.ty, state)) { return false; }
    }
    state.put(id, 2);
    return true;
}

func declareTypes(m: TypedModule, a: Analysis) -> Bool {
    let t = a.tree;
    // Reserve nominal identities before resolving forward and recursive references.
    for (let i = 0; i < a.records.size(); i++) {
        let decl = a.records.getOr(i, 0);
        if (kindOf(t, decl) == "GenericStructDecl" || a.names.metadata.contains(decl)) { continue; }
        let kind = "record";
        if (kindOf(t, decl) == "UnionDecl") { kind = "union"; }
        if (kindOf(t, decl) == "EnumDecl") { kind = "enum"; }
        let info = TypeInfo(kind, declName(t, decl), decl, 0, 0, makeIRFields());
        let id = intern(m, "@" + toString(decl), info);
        if (id == 0) { report(a, decl, "Cannot allocate record"); return false; }
        m.symbols.put(decl, id);
    }
    for (let i = 0; i < a.records.size(); i++) {
        let decl = a.records.getOr(i, 0);
        if (kindOf(t, decl) == "GenericStructDecl" || a.names.metadata.contains(decl)) { continue; }
        let info = typeAt(m, m.symbols.getOr(decl, 0));
        let layout = recordLayout(a, decl);
        let body = layout.body;
        let node = astNode(t, body);
        for (let j = 0; j < node.count; j++) {
            let item = astAt(t, body, j);
            let id = item.child;
            let ty = resolveType(m, a, decl, recordField(t, layout, id));
            if (ty == 0 || !info.fields.push(IRField(id, declName(t, id), ty))) { return false; }
            m.symbols.put(id, ty);
        }
    }
    let state = makeTypeIndex();
    for (let i = 0; i < a.records.size(); i++) {
        let root = m.symbols.getOr(a.records.getOr(i, 0), 0);
        if (root != 0 && !checkSize(m, a, root, state)) { return false; }
    }
    return true;
}
