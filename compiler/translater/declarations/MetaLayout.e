import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.typesystem.types.Types;
import compiler.typesystem.inference.Shapes;
import std.strings;

// Layout calculations use the native target of the bootstrap driver. Keep
// intermediates wide and reject results outside the reflected Int range.
struct MetaLayout { let size: Int; let alignment: Int; let offset: Int; }

@private func aligned(n: Int64, alignment: Int) -> Int64 {
    let a = Int64(alignment);
    return n + (a - n % a) % a;
}

func metaLayout(s: Scope, id: Int, ty: String, index: Int, depth: Int = 0) -> MetaLayout {
    let bad = MetaLayout(0, 1, -1);
    if (depth >= 64) { reject(s, id, "Recursive value layout"); return bad; }
    let width = numericWidth(ty) / 8;
    if (ty == "Bool") { width = 1; }
    if (ty == "String" || pointerBase(ty) != "") { width = sizeOf(String); }
    if (width > 0) { return MetaLayout(width, width, -1); }
    let element = arrayElement(ty);
    if (element != "") {
        let n = parseInt(ty[len(element)+2:len(ty)-1]);
        let item = metaLayout(s, id, element, -1, depth+1);
        if (!n.ok || n.value < 0 || Int64(item.size) * Int64(n.value) > Int64(2147483647)) {
            reject(s, id, "Array layout overflow"); return bad;
        }
        return MetaLayout(item.size * n.value, item.alignment, -1);
    }
    let t = s.analysis.tree;
    let layout = layoutForType(s, id, ty);
    if (layout.body == 0) { reject(s, id, "No native layout for " + ty); return bad; }
    let node = astNode(t, layout.body);
    let total = Int64(0);
    let alignment = 1;
    let offset = -1;
    for (let i = 0; i < node.count; i++) {
        let field = astAt(t, layout.body, i);
        let item = metaLayout(s, id, recordField(t, layout, field.child), -1, depth+1);
        if (s.analysis.issues.size() > 0) { return bad; }
        if (item.alignment > alignment) { alignment = item.alignment; }
        total = aligned(total, item.alignment);
        if (i == index) { offset = Int(total); }
        total += Int64(item.size);
    }
    total = aligned(total, alignment);
    if (total > Int64(2147483647)) { reject(s, id, "Type layout overflow"); return bad; }
    return MetaLayout(Int(total), alignment, offset);
}

func describeFields(s: Scope, id: Int, ty: String) -> RuleValue {
    let a = s.analysis;
    let t = a.tree;
    let fields = makeMetaFields();
    if (ty != "") {
        let layout = layoutForType(s, id, ty);
        if (layout.body == 0) { reject(s, id, "fields expects a struct type"); return RuleValue("error", "", 0); }
        let node = astNode(t, layout.body);
        for (let i = 0; i < node.count; i++) {
            let field = astAt(t, layout.body, i).child;
            let writable = kindOf(t, childOf(t, field, "type")) != "ConstType";
            fields.push(MetaField(declName(t, field), recordField(t, layout, field), writable));
        }
    }
    a.meta.owners.put(a.meta.lists.size(), ty);
    a.meta.lists.push(fields);
    return RuleValue("Fields", ty, a.meta.lists.size()-1);
}

@private func makeNameNode(t: AstTree, span: AstSpan, kind: String, name: String) -> Int {
    let data = makeAstValues();
    data.push(astText("name", name));
    return astMake(t, kind, span, data).id;
}

// Intern by ordered shape within the invoking module. Synthetic declarations
// use the normal record path so field binding and typed IR agree on identity.
func generatedType(s: Scope, id: Int, fields: MetaFields, declaration: Int = 0, specialization: String = "") -> RuleValue {
    let a = s.analysis;
    let t = a.tree;
    let bad = RuleValue("error", "", 0);
    if (fields.size() == 0) { reject(s, id, "recordOf expects nonempty Fields"); return bad; }
    // Local declarations remain distinct even when their field shapes coincide.
    let key = toString(s.unit) + ":" + toString(declaration) + specialization;
    let seen = makeTypeArgs();
    for (let i = 0; i < fields.size(); i++) {
        let field = fields.getOr(i, MetaField("", "", false));
        let name = field.name;
        if (len(name) == 0 || field.ty == "Void") { reject(s, id, "Invalid record field"); return bad; }
        for (let j = 0; j < len(name); j++) {
            let c = view(name).byteAt(j);
            if (!(c == 95 || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (j > 0 && c >= 48 && c <= 57))) {
                reject(s, id, "recordOf expects a valid field name"); return bad;
            }
        }
        if (seen.contains(name)) { reject(s, id, "Duplicate field: " + name); return bad; }
        seen.put(name, field.ty);
        key = key + "|" + name + ":" + field.ty;
    }
    if (a.meta.shapes.contains(key)) { return RuleValue("Type", a.meta.shapes.getOr(key, ""), 0); }
    let name = "$record" + toString(a.meta.shapes.size());
    let site = astNode(t, id).span;
    let span = AstSpan(s.unit, site.begin, site.end);
    let members = makeAstValues();
    for (let i = 0; i < fields.size(); i++) {
        let field = fields.getOr(i, MetaField("", "", false));
        let data = makeAstValues();
        data.push(astChild("name", makeNameNode(t, span, "Identifier", field.name)));
        data.push(astChild("type", makeNameNode(t, span, "NamedType", field.ty)));
        if (declaration != 0) {
            let source = astAt(t, childOf(t, declaration, "body"), i).child;
            let init = childOf(t, source, "initializer");
            if (init != 0) { data.push(astChild("initializer", init)); }
        }
        let decl = astMake(t, "VarDecl", span, data);
        if (decl.id == 0) { reject(s, id, decl.error); return bad; }
        noteType(a, decl.id, field.ty);
        members.push(astChild("statements", decl.id));
    }
    let data = makeAstValues();
    data.push(astChild("name", makeNameNode(t, span, "Identifier", name)));
    data.push(astChild("body", astMake(t, "Block", span, members).id));
    let record = astMake(t, "StructDecl", span, data);
    if (record.id == 0) { reject(s, id, record.error); return bad; }
    a.records.push(record.id);
    rememberRecord(a, record.id);
    a.meta.shapes.put(key, name);
    return RuleValue("Type", name, 0);
}
