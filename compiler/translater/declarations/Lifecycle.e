import compiler.ir.typed.Model;
import compiler.ast.Tree;
import compiler.translater.declarations.Scope;
import compiler.typesystem.inference.Shapes;
import std.strings;

// Annotation spellings are local to a source unit. Resolved handlers travel
// with the record, and an importing unit looks them up through its imports.
@private func lifeKey(unit: Int, name: String) -> String {
    return toString(unit) + ":" + name;
}

func lifeEvent(a: Analysis, unit: Int, name: String) -> String {
    return a.names.imports.getOr("life.event:" + lifeKey(unit, name), "");
}

func lifePolicy(a: Analysis, unit: Int, name: String) -> String {
    return a.names.imports.getOr("life.policy:" + lifeKey(unit, name), "");
}

func lifePriority(a: Analysis, unit: Int, name: String) -> Int {
    let parsed = parseInt(a.names.imports.getOr("life.priority:" + lifeKey(unit, name), "0"));
    if (!parsed.ok) { return 0; }
    return parsed.value;
}

@private func boundHere(a: Analysis, unit: Int, ty: String) -> Bool {
    return a.names.imports.getOr("life.bound:" + lifeKey(unit, ty), "") != "";
}

@private func lifeOwner(a: Analysis, unit: Int, ty: String) -> Int {
    if (boundHere(a, unit, ty)) { return unit; }
    let visible = a.imports.getOr(unit, makeAssigned());
    for (let i = 0; i < visible.size(); i++) {
        let other = visible.getOr(i, 0);
        if (boundHere(a, other, ty)) { return other; }
    }
    return unit;
}

func lifeHandler(a: Analysis, unit: Int, ty: String, event: String, priority: Int) -> Int {
    let owner = lifeOwner(a, unit, ty);
    let parsed = parseInt(a.names.imports.getOr("life.bind:" + lifeKey(owner, ty) + ":" + event + ":" + toString(priority), "0"));
    if (!parsed.ok) { return 0; }
    return parsed.value;
}

func lifePriorities(a: Analysis, unit: Int, ty: String, event: String) -> String {
    let owner = lifeOwner(a, unit, ty);
    return a.names.imports.getOr("life.list:" + lifeKey(owner, ty) + ":" + event, "");
}

func managedType(a: Analysis, unit: Int, ty: String) -> Bool {
    if (ty == "" || ty == "Void") { return false; }
    if (lifePriorities(a, unit, ty, "onScopeExit") != "" || lifePriorities(a, unit, ty, "onBindingCopied") != "") { return true; }
    if (lifePriorities(a, unit, ty, "onBindingCreated") != "" || lifePriorities(a, unit, ty, "onBindingMoved") != "") { return true; }
    return false;
}

func declareLifecycle(a: Analysis, id: Int) -> Void {
    let t = a.tree;
    let name = declName(t, id);
    let event = textOf(t, childOf(t, id, "event"), "name");
    let policy = textOf(t, childOf(t, id, "policy"), "name");
    if (name == "public" || name == "private" || name == "comptime" || name == "c") {
        report(a, id, "Reserved modifier: @" + name);
        return;
    }
    if (event != "onBindingCreated" && event != "onBindingCopied" && event != "onBindingMoved" && event != "onScopeExit") {
        report(a, id, "Unknown lifecycle event: " + event);
        return;
    }
    if (policy != "exclusive" && policy != "compose") {
        report(a, id, "Unknown lifecycle policy: " + policy);
        return;
    }
    let unit = fileOf(t, id);
    if (lifeEvent(a, unit, name) != "") {
        report(a, id, "Duplicate lifecycle annotation: @" + name);
        return;
    }
    a.names.imports.put("life.event:" + lifeKey(unit, name), event);
    a.names.imports.put("life.policy:" + lifeKey(unit, name), policy);
    a.names.imports.put("life.priority:" + lifeKey(unit, name), toString(Int(astGet(t, id, "priority").number)));
}

@private func appendPriority(a: Analysis, unit: Int, ty: String, event: String, priority: Int) -> Bool {
    let key = "life.list:" + lifeKey(unit, ty) + ":" + event;
    let list = a.names.imports.getOr(key, "");
    let token = toString(priority);
    let parts = splitPriorities(list);
    for (let i = 0; i < parts.size(); i++) {
        if (parts.getOr(i, "") == token) { return false; }
        let current = parseInt(parts.getOr(i, "0"));
        if (current.ok && current.value > priority) {
            let next = "";
            for (let j = 0; j < i; j++) {
                if (next != "") { next = next + ","; }
                next = next + parts.getOr(j, "");
            }
            if (next != "") { next = next + ","; }
            next = next + token;
            for (let j = i; j < parts.size(); j++) { next = next + "," + parts.getOr(j, ""); }
            a.names.imports.put(key, next);
            return true;
        }
    }
    if (list != "") { list = list + ","; }
    a.names.imports.put(key, list + token);
    return true;
}

func splitPriorities(list: String) -> TypeParts {
    let parts = makeTypeParts();
    if (list == "") { return parts; }
    let start = 0;
    for (let i = 0; i <= len(list); i++) {
        if (i == len(list) || list[i:i + 1] == ",") {
            parts.push(list[start:i]);
            start = i + 1;
        }
    }
    return parts;
}

func bindLifecycle(a: Analysis, fn: Int) -> Void {
    let t = a.tree;
    let node = astNode(t, fn);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, fn, i);
        if (item.field != "modifiers") { continue; }
        let tag = textOf(t, item.child, "name");
        if (tag == "c" || tag == "$variadic" || tag == "public" || tag == "private" || tag == "comptime") { continue; }
        let unit = fileOf(t, fn);
        let event = lifeEvent(a, unit, tag);
        if (event == "") { continue; }
        let params = parameters(t, fn);
        if (params.size() != 1 || childOf(t, fn, "body") == 0) {
            report(a, fn, "Expected @" + tag + " on func(local record) -> Void");
            return;
        }
        let ty = annotation(t, params.getOr(0, 0), "type");
        let record = recordForName(a, unit, ty);
        let result = annotation(t, fn, "result");
        let copies = event == "onBindingCopied" && result == ty && lifePolicy(a, unit, tag) == "exclusive";
        if (record == 0 || (result != "Void" && !copies)) {
            report(a, fn, "Expected @" + tag + " on func(local record) -> Void");
            return;
        }
        let policy = lifePolicy(a, unit, tag);
        let priority = lifePriority(a, unit, tag);
        let existing = a.names.imports.getOr("life.list:" + lifeKey(unit, ty) + ":" + event, "");
        if (existing != "" && (policy == "exclusive" || a.names.imports.getOr("life.exclusive:" + lifeKey(unit, ty) + ":" + event, "") == "1")) {
            report(a, fn, "Exclusive lifecycle conflict for " + ty);
            return;
        }
        if (!appendPriority(a, unit, ty, event, priority)) {
            report(a, fn, "Duplicate lifecycle priority " + toString(priority) + " for " + ty);
            return;
        }
        a.names.imports.put("life.bind:" + lifeKey(unit, ty) + ":" + event + ":" + toString(priority), toString(fn));
        a.names.imports.put("life.bound:" + lifeKey(unit, ty), "1");
        if (policy == "exclusive") { a.names.imports.put("life.exclusive:" + lifeKey(unit, ty) + ":" + event, "1"); }
    }
}

@private func recordForName(a: Analysis, unit: Int, name: String) -> Int {
    let found = 0;
    for (let i = 0; i < a.records.size(); i++) {
        let id = a.records.getOr(i, 0);
        if (declName(a.tree, id) != name) { continue; }
        if (fileOf(a.tree, id) == unit) { return id; }
        if (found == 0 && (kindOf(a.tree, id) == "StructDecl" || kindOf(a.tree, id) == "RecordSpecialization")) { found = id; }
    }
    if (found != 0) { return found; }
    // Specializations are interned after unit checks, so a handler written
    // against Box(Int) still has to bind to the generic record Box.
    let family = familyName(name);
    if (family == "") { return 0; }
    for (let i = 0; i < a.records.size(); i++) {
        let id = a.records.getOr(i, 0);
        if (kindOf(a.tree, id) != "GenericStructDecl" || declName(a.tree, id) != family) { continue; }
        if (fileOf(a.tree, id) == unit) { return id; }
        if (found == 0) { found = id; }
    }
    return found;
}

func requireCopyHandler(a: Analysis, id: Int, ty: String) -> Void {
    let unit = fileOf(a.tree, id);
    let owner = lifeOwner(a, unit, ty);
    if (lifePriorities(a, unit, ty, "onScopeExit") == "") { return; }
    if (a.names.imports.getOr("life.exclusive:" + lifeKey(owner, ty) + ":onScopeExit", "") != "1") { return; }
    if (lifePriorities(a, unit, ty, "onBindingCopied") == "") {
        report(a, id, "Copy of managed value requires onBindingCopied");
    }
}
