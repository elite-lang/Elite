import compiler.ir.typed.Model;
import compiler.ast.Tree;
import compiler.translater.declarations.Scope;
import compiler.typesystem.inference.Shapes;
import std.strings;

func lifeEvent(a: Analysis, name: String) -> String {
    return a.names.imports.getOr("life.event:" + name, "");
}

func lifePolicy(a: Analysis, name: String) -> String {
    return a.names.imports.getOr("life.policy:" + name, "");
}

func lifePriority(a: Analysis, name: String) -> Int {
    let parsed = parseInt(a.names.imports.getOr("life.priority:" + name, "0"));
    if (!parsed.ok) { return 0; }
    return parsed.value;
}

func lifeHandler(a: Analysis, ty: String, event: String, priority: Int) -> Int {
    let parsed = parseInt(a.names.imports.getOr("life.bind:" + ty + ":" + event + ":" + toString(priority), "0"));
    if (!parsed.ok) { return 0; }
    return parsed.value;
}

func lifePriorities(a: Analysis, ty: String, event: String) -> String {
    return a.names.imports.getOr("life.list:" + ty + ":" + event, "");
}

func managedType(a: Analysis, ty: String) -> Bool {
    if (ty == "" || ty == "Void") { return false; }
    if (lifePriorities(a, ty, "onScopeExit") != "" || lifePriorities(a, ty, "onBindingCopied") != "") { return true; }
    if (lifePriorities(a, ty, "onBindingCreated") != "" || lifePriorities(a, ty, "onBindingMoved") != "") { return true; }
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
    if (lifeEvent(a, name) != "") {
        report(a, id, "Duplicate lifecycle annotation: @" + name);
        return;
    }
    a.names.imports.put("life.event:" + name, event);
    a.names.imports.put("life.policy:" + name, policy);
    a.names.imports.put("life.priority:" + name, toString(Int(astGet(t, id, "priority").number)));
}

@private func appendPriority(a: Analysis, ty: String, event: String, priority: Int) -> Bool {
    let key = "life.list:" + ty + ":" + event;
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
        let event = lifeEvent(a, tag);
        if (event == "") { continue; }
        let params = parameters(t, fn);
        if (params.size() != 1 || childOf(t, fn, "body") == 0 || annotation(t, fn, "result") != "Void") {
            report(a, fn, "Expected @" + tag + " on func(local record) -> Void");
            return;
        }
        let ty = annotation(t, params.getOr(0, 0), "type");
        let record = recordForName(a, fileOf(t, fn), ty);
        if (record == 0) {
            report(a, fn, "Expected @" + tag + " on func(local record) -> Void");
            return;
        }
        let policy = lifePolicy(a, tag);
        let priority = lifePriority(a, tag);
        let existing = lifePriorities(a, ty, event);
        if (existing != "" && (policy == "exclusive" || a.names.imports.getOr("life.exclusive:" + ty + ":" + event, "") == "1")) {
            report(a, fn, "Exclusive lifecycle conflict for " + ty);
            return;
        }
        if (!appendPriority(a, ty, event, priority)) {
            report(a, fn, "Duplicate lifecycle priority " + toString(priority) + " for " + ty);
            return;
        }
        a.names.imports.put("life.bind:" + ty + ":" + event + ":" + toString(priority), toString(fn));
        if (policy == "exclusive") { a.names.imports.put("life.exclusive:" + ty + ":" + event, "1"); }
    }
}

@private func recordForName(a: Analysis, unit: Int, name: String) -> Int {
    for (let i = 0; i < a.records.size(); i++) {
        let id = a.records.getOr(i, 0);
        if (declName(a.tree, id) == name && (fileOf(a.tree, id) == unit || kindOf(a.tree, id) == "StructDecl" || kindOf(a.tree, id) == "RecordSpecialization")) {
            return id;
        }
    }
    return 0;
}

func requireCopyHandler(a: Analysis, id: Int, ty: String) -> Void {
    if (lifePriorities(a, ty, "onScopeExit") == "") { return; }
    if (a.names.imports.getOr("life.exclusive:" + ty + ":onScopeExit", "") != "1") { return; }
    if (lifePriorities(a, ty, "onBindingCopied") == "") {
        report(a, id, "Copy of managed value requires onBindingCopied");
    }
}
