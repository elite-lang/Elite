import compiler.translater.statements.Statements;
import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.typesystem.types.Types;
import std.strings;

@private func nameNode(t: AstTree, span: AstSpan, kind: String, name: String) -> Int {
    let data = makeAstValues();
    data.push(astText("name", name));
    return astMake(t, kind, span, data).id;
}

@private func internOne(a: Analysis, site: Int, name: String) -> Void {
    let family = familyName(name);
    if (family == "" || family == "Fn" || family == "CFn") { return; }
    let unit = fileOf(a.tree, site);
    let visible = a.imports.getOr(unit, makeAssigned());
    let scope = Scope(a, unit, visible, makeSymbols(), makeAssigned(), "", false, true, loopPaths(false), makeTypeArgs(), makeNodeTypes());
    for (let i = 0; i < a.records.size(); i++) {
        if (declName(a.tree, a.records.getOr(i, 0)) == name) { return; }
    }
    let template = genericRecord(scope, family);
    if (template <= 0) { return; }
    let params = parameters(a.tree, template);
    let parts = typeParts(name);
    if (parts.size() != params.size()) { return; }
    let bound = makeTypeArgs();
    for (let i = 0; i < params.size(); i++) {
        let part = parts.getOr(i, "");
        internOne(a, site, part);
        bound.put(textOf(a.tree, params.getOr(i, 0), "name"), part);
    }
    let span = AstSpan(fileOf(a.tree, template), astNode(a.tree, site).span.begin, astNode(a.tree, site).span.end);
    let body = childOf(a.tree, template, "body");
    let data = makeAstValues();
    data.push(astChild("name", nameNode(a.tree, span, "Identifier", name)));
    data.push(astChild("body", body));
    let record = astMake(a.tree, "StructDecl", span, data);
    if (record.id == 0) { report(a, site, record.error); return; }
    a.records.push(record.id);
    rememberRecord(a, record.id);
    a.layouts.put(record.id, RecordLayout(body, bound));
}

func internRecords(a: Analysis) -> Void {
    for (let i = 0; i < a.types.size(); i++) {
        internOne(a, a.types.keyOr(i, 0), a.types.getOr(a.types.keyOr(i, 0), ""));
    }
    for (let i = 0; i < a.layouts.size(); i++) {
        let layout = a.layouts.getOr(a.layouts.keyOr(i, 0), RecordLayout(0, makeTypeArgs()));
        for (let j = 0; j < layout.args.size(); j++) {
            internOne(a, layout.body, layout.args.getOr(layout.args.keyOr(j, ""), ""));
        }
    }
}

@private func cloneNode(t: AstTree, id: Int, remap: NodeRefs) -> Int {
    if (id == 0) { return 0; }
    if (remap.contains(id)) { return remap.getOr(id, 0); }
    let node = astNode(t, id);
    let fields = makeAstValues();
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.tag == "Child") {
            fields.push(astChild(item.field, cloneNode(t, item.child, remap)));
        } else if (item.tag == "Text") {
            fields.push(astText(item.field, item.text));
        } else if (item.tag == "Integer") {
            fields.push(astInteger(item.field, item.number));
        } else {
            fields.push(item);
        }
    }
    let made = astMake(t, node.kind, node.span, fields);
    remap.put(id, made.id);
    return made.id;
}

@private func cloneFor(a: Analysis, index: Int) -> Int {
    if (index < a.clones.size() && a.clones.getOr(index, 0) != 0) { return a.clones.getOr(index, 0); }
    while (a.clones.size() <= index) { a.clones.push(0); }
    let instance = a.instances.getOr(index, specialization(0, makeTypeArgs()));
    let remap = makeNodeRefs();
    let cloned = cloneNode(a.tree, instance.fn, remap);
    a.functions.push(cloned);
    rememberFunction(a, cloned, a.names.functions.getOr(instance.fn, declName(a.tree, instance.fn)));
    a.clones.set(index, cloned);
    return cloned;
}

func rebindCalls(a: Analysis) -> Void {
    for (let i = 0; i < a.calls.size(); i++) {
        let site = a.calls.keyOr(i, 0);
        let index = a.calls.getOr(site, -1);
        if (index < 0 || index >= a.clones.size()) { continue; }
        let cloned = a.clones.getOr(index, 0);
        if (cloned == 0) { continue; }
        let callee = childOf(a.tree, site, "callee");
        if (callee != 0) { a.bindings.put(callee, cloned); }
        a.bindings.put(site, cloned);
    }
}

@private func publishClone(a: Analysis, cloned: Int, actual: TypeArgs) -> Void {
    let result = applyTypes(actual, annotation(a.tree, cloned, "result"));
    noteType(a, cloned, result);
    let resultNode = childOf(a.tree, cloned, "result");
    if (resultNode != 0) { noteType(a, resultNode, result); }
    let params = parameters(a.tree, cloned);
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        if (annotation(a.tree, param, "type") == "Type") {
            noteType(a, param, actual.getOr(declName(a.tree, param), declName(a.tree, param)));
            continue;
        }
        let ty = a.types.getOr(param, "");
        if (ty == "") { ty = applyTypes(actual, annotation(a.tree, param, "type")); }
        noteType(a, param, ty);
        let typeNode = childOf(a.tree, param, "type");
        if (typeNode != 0) { noteType(a, typeNode, ty); }
    }
}

func specializeInstances(a: Analysis) -> Void {
    internRecords(a);
    let i = 0;
    while (i < a.instances.size()) {
        let instance = a.instances.getOr(i, specialization(0, makeTypeArgs()));
        let concrete = instance.actual.size() > 0;
        for (let j = 0; concrete && j < instance.actual.size(); j++) {
            let key = instance.actual.keyOr(j, "");
            if (instance.actual.getOr(key, "") == "" || instance.actual.getOr(key, "") == key) { concrete = false; }
        }
        if (!concrete) { i++; continue; }
        let cloned = cloneFor(a, i);
        let unit = fileOf(a.tree, instance.fn);
        let visible = a.imports.getOr(unit, makeAssigned());
        checkFunction(a, cloned, visible, a.policies.contains(instance.fn), instance.actual);
        if (a.issues.size() > 0) { return; }
        publishClone(a, cloned, instance.actual);
        internRecords(a);
        i++;
    }
    rebindCalls(a);
}

func specialized(a: Analysis, fn: Int) -> Bool {
    for (let i = 0; i < a.clones.size(); i++) {
        if (a.clones.getOr(i, 0) == fn) { return true; }
    }
    return false;
}
