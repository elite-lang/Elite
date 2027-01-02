import compiler.translater.typed.Frame;
import std.strings;
import compiler.ir.typed.Module;
import compiler.translater.typed.Types;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.translater.declarations.Generics;
import compiler.typesystem.types.Types;
import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;

struct ArrayView { let root: Int; let slot: Int; let setup: Int; let length: Int; }
specialize ArrayViews = std.Map(Int, ArrayView);

specialize BlockStack = std.SharedVector(IRIds);
@private struct Builder {
    let patches: TypeIndex;
    let activePatches: TypeIndex;
    let a: Analysis;
    let m: TypedModule;
    let signatures: TypeIndex;
    let views: ArrayViews;
    let borrowed: TypeIndex;
    let bodies: TypeIndex;
    let borrowArgs: TypeIndex;
}

@private func fail(b: Builder, site: Int, message: String) -> Int {
    report(b.a, site, message);
    return 0;
}

@private func emit(b: Builder, id: Int, op: String, ty: Int, decl: Int, args: IRIds,
                   place: Int = 0, literal: Int64 = 0) -> Int {
    if (ty == 0 || b.a.issues.size() != 0) { return 0; }
    if (!b.m.values.push(Value(op, ty, id, decl, place, literal, args))) {
        return fail(b, id, "Cannot allocate typed value");
    }
    return b.m.values.size();
}

// The selected field and payload travel together through Typed IR.
@private func unionValue(b: Builder, id: Int, ty: Int) -> Int {
    let t = b.a.tree;
    let arg = childOf(t, id, "arguments");
    let field = b.a.bindings.getOr(arg, 0);
    let input = operand(b, childOf(t, arg, "value"), b.m.symbols.getOr(field, 0));
    let args = makeIRIds();
    if (input == 0 || !args.push(input)) { return fail(b, id, "Invalid union payload"); }
    return emit(b, id, "unionValue", ty, field, args);
}

@private func operand(b: Builder, site: Int, expected: Int) -> Int {
    let id = expression(b, site);
    if (id == 0) { return 0; }
    let value = valueAt(b.m, id);
    if (value.ty == expected) { return id; }
    let from = typeAt(b.m, value.ty);
    let target = typeAt(b.m, expected);
    // B6 has checked the import policy and literal bounds. Make the conversion
    // explicit so a backend never needs to infer the destination type.
    if ((numericWidth(from.name) > 0 && numericWidth(target.name) > 0) ||
        (from.kind == "ptr" && target.kind == "constptr" && from.element == target.element)) {
        let args = makeIRIds();
        args.push(id);
        return emit(b, site, "convert", expected, 0, args);
    }
    return fail(b, site, "Typed operand mismatch: " + from.name + " vs " + target.name);
}

// Reflection exposes the full numeric widths even when the source uses aliases.
@private func reflectedName(name: String) -> String {
    if (name == "Int") { return "Int32"; }
    if (name == "Float") { return "Float64"; }
    let element = arrayElement(name);
    if (element != "") { return "[" + reflectedName(element) + "; " + name[len(element) + 2:]; }
    let base = pointerBase(name);
    if (base != "") { return name[:len(name) - len(base)] + reflectedName(base); }
    let parts = fnParts(name);
    if (parts.size() == 0) { return name; }
    let label = familyName(name) + "(";
    for (let i = 0; i < parts.size(); i++) {
        if (i > 0) { label = label + ", "; }
        label = label + reflectedName(parts.getOr(i, ""));
    }
    return label + ")";
}

@private func borrowArg(b: Builder, actual: Int, expected: Int) -> Int {
    let t = b.a.tree;
    let target = typeAt(b.m, expected);
    if ((target.kind == "ptr" || target.kind == "constptr") &&
        pointerBase(b.a.types.getOr(actual, "")) == "") {
        let placeArg = actual;
        if (kindOf(t, actual) == "UnaryExpr" && (textOf(t, actual, "op") == "ref" || textOf(t, actual, "op") == "mut ref")) {
            placeArg = childOf(t, actual, "operand");
        }
        let p = location(b, placeArg);
        if (p == 0) { return 0; }
        return emit(b, actual, "addressOf", expected, 0, makeIRIds(), p);
    }
    return callOperand(b, actual, expected);
}

@private func call(b: Builder, id: Int) -> Int {
    let t = b.a.tree;
    let calleeId = childOf(t, id, "callee");
    let decl = b.a.bindings.getOr(calleeId, 0);
    let init = childOf(t, decl, "initializer");
    if (kindOf(t, calleeId) == "CallExpr") { init = calleeId; }
    let generated = b.a.meta.ir.nodes.getOr(init, emptyHandle());
    if (generated.op == "function") { decl = generated.target; }
    if (b.patches.contains(decl)) { decl = b.patches.getOr(decl, 0); }
    let ty = b.m.symbols.getOr(decl, 0);
    let params = makeIRFields();
    if (kindOf(t, decl) == "UnionDecl") { return unionValue(b, id, ty); }
    let op = "construct";
    if (b.signatures.contains(decl)) {
        let fn = b.m.functions.getOr(b.signatures.getOr(decl, -1), Function(0, "", 0, makeIRFields(), makeIRIds()));
        params = fn.params;
        op = "call";
    } else if (kindOf(t, decl) == "GenericStructDecl") {
        ty = resolveType(b.m, b.a, id, b.a.types.getOr(id, ""));
        let record = typeAt(b.m, ty);
        params = record.fields;
    } else if (decl != 0 && (kindOf(t, decl) == "StructDecl" || kindOf(t, decl) == "RecordSpecialization")) {
        let record = typeAt(b.m, ty);
        params = record.fields;
    } else {
        let callee = childOf(t, id, "callee");
        let name = textOf(t, callee, "name");
        let input = childOf(t, id, "arguments");
        ty = resolveType(b.m, b.a, id, b.a.types.getOr(id, ""));
        if (decl == 0 && name == "Int64") { return operand(b, input, ty); }
        let items = makeIRIds();
        if (decl == 0 && name == "typeName") {
            let label = b.a.types.getOr(input, "");
            if (kindOf(t, input) == "CallExpr" && callName(t, childOf(t, input, "callee")) == "typeOf" &&
                b.a.bindings.getOr(childOf(t, input, "callee"), 0) == 0) {
                label = b.a.types.getOr(childOf(t, input, "arguments"), "");
            } else if (label == "Type") {
                return fail(b, input, "Cannot lower computed type name");
            }
            let index = b.m.strings.size();
            if (label == "" || !b.m.strings.push(reflectedName(label))) { return fail(b, id, "Missing type name"); }
            return emit(b, id, "string", ty, 0, items, 0, Int64(index));
        }
        // Widen an unsigned string byte directly to the scalar backend's Int.
        if (decl == 0 && canonicalType(name) == "Int" && kindOf(t, input) == "IndexExpr") {
            let base = childOf(t, input, "object");
            if (b.a.types.getOr(base, "") == "String") {
                items.push(expression(b, base));
                items.push(operand(b, childOf(t, input, "indices"), ty));
                return emit(b, id, "ByteAt", ty, 0, items);
            }
        }
        if (decl == 0 && name == "len") {
            if (startsWith(b.a.types.getOr(input, ""), "[]")) {
                let slice = arrayView(b, input);
                if (slice.root == 0) { return 0; }
                if (slice.setup != 0) { items.push(slice.setup); }
                return emit(b, id, "viewLength", ty, slice.slot, items);
            }
            items.push(expression(b, input));
            let length = "Count";
            if (b.a.types.getOr(input, "") == "String") { length = "Length"; }
            return emit(b, id, length, ty, 0, items);
        }
        if (name == "Int" && textOf(t, input, "op") == "-") {
            let left = childOf(t, input, "left");
            if (pointerBase(b.a.types.getOr(left, "")) != "") {
                items.push(expression(b, left));
                items.push(expression(b, childOf(t, input, "right")));
                return emit(b, id, "Distance", ty, 0, items);
            }
        }
        if (decl == 0 && numericWidth(canonicalType(name)) > 0 && numericWidth(b.a.types.getOr(input, "")) > 0) { return operand(b, input, ty); }
        if (decl == 0 && name == "Int") {
            let inputType = typeAt(b.m, resolveType(b.m, b.a, input, b.a.types.getOr(input, "")));
            if (inputType.kind == "enum") {
                let actual = makeIRIds();
                actual.push(expression(b, input));
                return emit(b, id, "tagInt", ty, 0, actual);
            }
        }
        items.push(expression(b, callee));
        let parts = fnParts(b.a.types.getOr(callee, ""));
        let callNode = astNode(t, id);
        for (let j = 0; j < callNode.count; j++) {
            let actual = astAt(t, id, j);
            if (actual.field != "arguments") { continue; }
            let expected = resolveType(b.m, b.a, id, parts.getOr(items.size() - 1, ""));
            items.push(operand(b, actual.child, expected));
        }
        return emit(b, id, "indirect", ty, 0, items);
    }
    return directCall(b, id, op, ty, decl, params);
}

// Source lowering recovers evaluation order from the argument expression IDs.
// A no-op cast or empty block can return the inner value directly. Keep the
// outer site without changing the source of a nested call.
@private func callOperand(b: Builder, site: Int, expected: Int) -> Int {
    let arg = 0;
    if (expected == 0) { arg = expression(b, site); }
    else { arg = operand(b, site, expected); }
    if (arg == 0) { return 0; }
    let value = valueAt(b.m, arg);
    if (value.source == site) { return arg; }
    let items = makeIRIds();
    items.push(arg);
    return emit(b, site, "valueBlock", value.ty, 0, items);
}

@private func directCall(b: Builder, id: Int, op: String, ty: Int, decl: Int, params: IRFields) -> Int {
    let t = b.a.tree;
    let node = astNode(t, id);
    let actuals = makeIRIds();
    let callee = childOf(t, id, "callee");
    if (op == "call" && kindOf(t, callee) == "MemberExpr" &&
        b.a.bindings.getOr(childOf(t, callee, "member"), 0) == decl) {
        actuals.push(childOf(t, callee, "object"));
    }
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field != "arguments") { continue; }
        if (op == "call" && b.a.types.getOr(item.child, "") == "Type") { continue; }
        actuals.push(item.child);
    }
    if (op == "call" && hasModifier(t, decl, "$variadic")) {
        let args = makeIRIds();
        for (let i = 0; i < actuals.size(); i++) {
            let actual = actuals.getOr(i, 0);
            if (kindOf(t, actual) == "NamedArg") { actual = childOf(t, actual, "value"); }
            let param = params.getOr(i, IRField(0, "", 0));
            if (param.ty == 0) {
                if (kindOf(t, actual) == "FloatLiteral") {
                    let index = b.m.strings.size();
                    if (!b.m.strings.push(textOf(t, actual, "spelling"))) { return fail(b, actual, "Missing float"); }
                    args.push(emit(b, actual, "double", resolveType(b.m, b.a, actual, "Float"), 0, makeIRIds(), 0, Int64(index)));
                } else { args.push(callOperand(b, actual, 0)); }
            } else {
                let arg = borrowArg(b, actual, param.ty);
                if (arg == 0 || !args.push(arg)) { return 0; }
            }
        }
        if (args.size() < params.size()) { return fail(b, id, "Typed IR requires all arguments"); }
        return emit(b, id, op, ty, decl, args);
    }
    let filled = makeIRIds();
    for (let i = 0; i < params.size(); i++) { filled.push(0); }
    let named = false;
    let positional = 0;
    for (let i = 0; i < actuals.size(); i++) {
        let actual = actuals.getOr(i, 0);
        let value = actual;
        let index = positional;
        if (kindOf(t, actual) == "NamedArg") {
            named = true;
            value = childOf(t, actual, "value");
            index = -1;
            let label = textOf(t, actual, "name");
            for (let j = 0; j < params.size(); j++) {
                if (params.getOr(j, IRField(0, "", 0)).name == label) { index = j; break; }
            }
            if (index < 0) { return fail(b, actual, "Unknown argument: " + label); }
        } else if (named) { return fail(b, actual, "Positional argument after named argument"); }
        else { positional++; }
        if (index >= params.size()) { return fail(b, id, "Too many arguments"); }
        if (filled.getOr(index, 0) != 0) { return fail(b, actual, "Duplicate argument"); }
        let param = params.getOr(index, IRField(0, "", 0));
        let arg = borrowArg(b, value, param.ty);
        if (arg == 0 || !filled.set(index, arg)) { return 0; }
    }
    let missing = false;
    for (let i = 0; i < params.size(); i++) {
        if (filled.getOr(i, 0) == 0) { missing = true; }
    }
    if (op == "call" && missing && familyName(b.a.types.getOr(id, "")) == "Fn") {
        return emit(b, id, "closure", resolveType(b.m, b.a, id, b.a.types.getOr(id, "")), decl, makeIRIds());
    }
    let args = makeIRIds();
    for (let i = 0; i < params.size(); i++) {
        let arg = filled.getOr(i, 0);
        if (arg == 0) {
            let param = params.getOr(i, IRField(0, "", 0));
            let key = "defaultValue";
            if (op == "construct" || op == "NewExpr") { key = "initializer"; }
            let fallback = childOf(t, param.decl, key);
            if (fallback == 0) { return fail(b, id, "Typed IR requires all arguments"); }
            arg = borrowArg(b, fallback, param.ty);
            if (arg == 0) { return 0; }
        }
        if (!args.push(arg)) { return 0; }
    }
    if (args.size() < params.size()) { return fail(b, id, "Typed IR requires all arguments"); }
    return emit(b, id, op, ty, decl, args);
}

@private func addPlace(b: Builder, p: Place) -> Int {
    if (p.ty == 0 || b.a.issues.size() != 0) { return 0; }
    if (!b.m.places.push(p)) { return fail(b, p.source, "Cannot allocate place"); }
    return b.m.places.size();
}

@private func rootPlace(b: Builder, id: Int, ty: Int, kind: String, writable: Bool) -> Int {
    let p = addPlace(b, Place(kind, ty, id, writable, id, 0, 0, 0));
    if (p == 0 || !b.m.roots.put(id, p)) { return fail(b, id, "Cannot bind storage"); }
    return p;
}

@private func promotedAllocation(b: Builder, decl: Int) -> Bool {
    let t = b.a.tree;
    if (kindOf(t, childOf(t, decl, "initializer")) != "NewExpr") { return false; }
    let info = typeAt(b.m, b.m.symbols.getOr(decl, 0));
    return info.kind != "ptr" && info.kind != "array";
}

// Slice descriptors are local, non-escaping borrows. Keep the storage place
// and evaluate the bounds exactly once, even if only the length is needed.
@private func arrayView(b: Builder, id: Int) -> ArrayView {
    let a = b.a;
    let t = a.tree;
    let empty = ArrayView(0, 0, 0, -1);
    let kind = kindOf(t, id);
    if (kind == "Identifier") {
        let decl = a.bindings.getOr(id, 0);
        if (b.views.contains(decl)) { return b.views.getOr(decl, empty); }
        let root = b.m.roots.getOr(decl, 0);
        let place = placeAt(b.m, root);
        let array = typeAt(b.m, place.ty);
        let element = typeAt(b.m, array.element);
        if ((place.kind == "local" || place.kind == "parameter") && array.kind == "array" &&
            (element.name == "Int" || element.name == "Bool")) {
            if (heapArray(array.name)) {
                if (place.kind != "parameter" && kindOf(t, childOf(t, decl, "initializer")) != "NewExpr") {
                    fail(b, id, "Expected a local heap allocation for slicing");
                    return empty;
                }
                b.borrowed.put(decl, root);
            }
            return ArrayView(root, 0, 0, array.extent);
        }
    }
    if (kind != "SliceExpr") {
        fail(b, id, "Expected a local Int or Bool array slice");
        return empty;
    }
    let source = arrayView(b, childOf(t, id, "object"));
    if (source.root == 0) { return empty; }
    let lo = childOf(t, id, "lower");
    let hi = childOf(t, id, "upper");
    let start = ParsedInt(true, 0);
    let end = ParsedInt(source.length >= 0, source.length);
    if (lo != 0) { start = constantInt(t, lo, a.bindings, a.types); }
    if (hi != 0) { end = constantInt(t, hi, a.bindings, a.types); }
    if ((source.length >= 0 && ((start.ok && start.value > source.length) ||
        (end.ok && end.value > source.length))) || (start.ok && end.ok && end.value < start.value)) {
        fail(b, id, "Slice bound out of range");
        return empty;
    }
    let length = -1;
    if (start.ok && end.ok) { length = end.value - start.value; }
    let args = makeIRIds();
    let ty = resolveType(b.m, a, id, "Int");
    if (lo == 0) { args.push(emit(b, id, "literal", ty, 0, makeIRIds())); }
    else { args.push(sliceCoordinate(b, lo)); }
    if (hi != 0) { args.push(sliceCoordinate(b, hi)); }
    let nothing = resolveType(b.m, a, id, "Void");
    let setup = emit(b, id, "view", nothing, source.slot, args, source.root);
    if (source.setup != 0) {
        let steps = makeIRIds();
        steps.push(source.setup);
        steps.push(setup);
        setup = emit(b, id, "block", nothing, 0, steps);
    }
    return ArrayView(source.root, id, setup, length);
}

@private func sliceCoordinate(b: Builder, id: Int) -> Int {
    if (b.a.types.getOr(id, "") != "Int") { return fail(b, id, "Expected Int slice coordinate"); }
    return expression(b, id);
}

@private func viewIndex(b: Builder, id: Int, base: Int) -> Int {
    let slice = arrayView(b, base);
    if (slice.root == 0) { return 0; }
    let pos = childOf(b.a.tree, id, "indices");
    let index = constantInt(b.a.tree, pos, b.a.bindings, b.a.types);
    if (index.ok && (index.value < 0 || (slice.length >= 0 && index.value >= slice.length))) {
        return fail(b, pos, "Slice index out of bounds");
    }
    let parent = placeAt(b.m, slice.root);
    let array = typeAt(b.m, parent.ty);
    let ty = resolveType(b.m, b.a, id, "Int");
    let args = makeIRIds();
    args.push(sliceCoordinate(b, pos));
    if (slice.setup != 0) { args.push(slice.setup); }
    let absolute = emit(b, id, "viewIndex", ty, slice.slot, args);
    let writable = (parent.writable || heapArray(array.name)) && !startsWith(b.a.types.getOr(base, ""), "[]const ");
    return addPlace(b, Place("index", array.element, id, writable, 0, slice.root, absolute, 0));
}

// Until general lifetime analysis is available, only borrow a fresh heap
// allocation that stays in this function. Do not allow a second owning
// reference, a rebind, or a use after its one top-level release.
@private func safeUse(b: Builder, id: Int, root: Int, live: Bool, direct: Bool) -> Bool {
    let a = b.a;
    let t = a.tree;
    let node = astNode(t, id);
    if (node.kind == "Identifier") {
        let decl = a.bindings.getOr(id, 0);
        if (b.m.roots.getOr(decl, 0) == root) { return live && (direct || b.borrowArgs.contains(id)); }
        let view = b.views.getOr(decl, ArrayView(0, 0, 0, -1));
        return view.root != root || live;
    }
    let active = live && node.kind != "LambdaExpr" && node.kind != "DeferStmt";
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.child == 0) { continue; }
        let access = item.field == "object" && (node.kind == "IndexExpr" || node.kind == "SliceExpr");
        if (node.kind == "CallExpr" && item.field == "arguments" && a.bindings.getOr(id, 0) == 0 &&
            textOf(t, childOf(t, id, "callee"), "name") == "len") { access = true; }
        if (!safeUse(b, item.child, root, active, access)) { return false; }
    }
    return true;
}

@private func checkBorrow(b: Builder, body: Int, owner: Int) -> Bool {
    let a = b.a;
    let t = a.tree;
    let node = astNode(t, body);
    let root = b.borrowed.getOr(owner, 0);
    let live = true;
    let cleanup = false;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, body, i);
        let action = item.child;
        if (kindOf(t, action) == "DeferStmt") { action = childOf(t, action, "action"); }
        if (kindOf(t, action) == "DeleteArrayStmt" && a.bindings.getOr(childOf(t, action, "target"), 0) == owner) {
            if (kindOf(t, owner) == "Parameter") { fail(b, action, "Cannot release a borrowed array parameter"); return false; }
            if (cleanup) { fail(b, action, "Repeated release of borrowed array"); return false; }
            cleanup = true;
            live = action != item.child;
        } else if (!safeUse(b, item.child, root, live, false)) {
            fail(b, item.child, "Unsafe use of borrowed array");
            return false;
        }
    }
    return true;
}

// Heap-backed views borrow an allocation owned by one caller. Propagate the
// restriction in both directions across direct argument/parameter pairs.
// Iterate to a fixed point so source order and recursive calls do not matter.
@private func checkHeapViews(b: Builder) -> Bool {
    let t = b.a.tree;
    let m = b.m;
    if (b.borrowed.size() == 0) { return true; }
    let previous = -1;
    while (previous != b.borrowed.size()) {
        previous = b.borrowed.size();
        for (let i = 1; i <= m.values.size(); i++) {
            let v = valueAt(m, i);
            if (v.op != "call" && v.op != "closure") { continue; }
            let fn = m.functions.getOr(b.signatures.getOr(v.decl, -1), Function(0, "", 0, makeIRFields(), makeIRIds()));
            for (let j = 0; j < fn.params.size(); j++) {
                let param = fn.params.getOr(j, IRField(0, "", 0));
                let info = typeAt(m, param.ty);
                if (!heapArray(info.name)) { continue; }
                if (v.op == "closure") {
                    if (b.borrowed.contains(param.decl)) {
                        fail(b, v.source, "Cannot call a borrowing function indirectly");
                        return false;
                    }
                    continue;
                }
                let actual = valueAt(m, v.operands.getOr(j, 0));
                let place = placeAt(m, actual.place);
                if (!b.borrowed.contains(param.decl) && !b.borrowed.contains(place.decl)) { continue; }
                if (actual.op != "load" || kindOf(t, actual.source) != "Identifier" ||
                    (place.kind != "parameter" && (place.kind != "local" ||
                        kindOf(t, childOf(t, place.decl, "initializer")) != "NewExpr"))) {
                    fail(b, v.source, "Expected a local heap allocation or borrowed array parameter");
                    return false;
                }
                b.borrowed.put(param.decl, m.roots.getOr(param.decl, 0));
                b.borrowed.put(place.decl, actual.place);
                b.borrowArgs.put(actual.source, param.decl);
            }
        }
    }
    for (let i = 0; i < b.borrowed.size(); i++) {
        let owner = b.borrowed.keyOr(i, 0);
        let body = b.bodies.getOr(owner, 0);
        if (kindOf(t, body) != "Block") {
            fail(b, owner, "Expected a function body for borrowed storage");
            return false;
        }
        if (!checkBorrow(b, body, owner)) { return false; }
    }
    return true;
}

@private func location(b: Builder, id: Int) -> Int {
    let a = b.a;
    let t = a.tree;
    let kind = kindOf(t, id);
    // A projected compile-time aggregate has no runtime root. Materialize
    // it once as an immutable temporary before evaluating dynamic indices.
    let folded = a.meta.folded.getOr(id, RuleValue("", "", 0));
    if (folded.kind != "String" && (folded.text == "record" || folded.text == "array")) {
        let input = constantValue(b, id, folded);
        if (input == 0) { return 0; }
        let constant = valueAt(b.m, input);
        return addPlace(b, Place("temporary", constant.ty, id, false, 0, 0, input, 0));
    }
    if (kind == "Identifier") {
        let decl = a.bindings.getOr(id, 0);
        if (b.views.contains(decl)) { return fail(b, id, "Cannot rebind or escape an array slice"); }
        if (promotedAllocation(b, decl)) {
            return fail(b, id, "Escaping local allocation");
        }
        let root = b.m.roots.getOr(decl, 0);
        if (root == 0) { return fail(b, id, "Unbound typed local"); }
        let stored = typeAt(b.m, placeAt(b.m, root).ty);
        // Ownership parameters are stored as pointers while the checked type is the referent.
        if ((stored.kind == "ptr" || stored.kind == "constptr") && pointerBase(a.types.getOr(id, "")) == "") {
            let loaded = emit(b, id, "load", placeAt(b.m, root).ty, 0, makeIRIds(), root);
            if (loaded == 0) { return 0; }
            return addPlace(b, Place("deref", stored.element, id, stored.kind == "ptr", 0, 0, loaded, 0));
        }
        return root;
    }
    if (kind == "UnaryExpr" && textOf(t, id, "op") == "*") {
        let target = childOf(t, id, "operand");
        let decl = a.bindings.getOr(target, 0);
        if (promotedAllocation(b, decl)) { return b.m.roots.getOr(decl, 0); }
        let input = expression(b, target);
        if (input == 0) { return 0; }
        let pointer = valueAt(b.m, input);
        let ptr = typeAt(b.m, pointer.ty);
        if (ptr.kind != "ptr" && ptr.kind != "constptr") { return fail(b, id, "Expected pointer"); }
        return addPlace(b, Place("deref", ptr.element, id, ptr.kind == "ptr", 0, 0, input, 0));
    }
    if (kind == "MemberExpr" || kind == "IndexExpr") {
        let object = childOf(t, id, "object");
        if (kind == "IndexExpr" && startsWith(a.types.getOr(object, ""), "[]")) {
            return viewIndex(b, id, object);
        }
        let base = 0;
        let owner = a.types.getOr(object, "");
        if (kind == "IndexExpr" && pointerBase(owner) != "") {
            let args = makeIRIds();
            args.push(expression(b, object));
            args.push(expression(b, childOf(t, id, "indices")));
            let ptr = resolveType(b.m, a, id, owner);
            let ty = typeAt(b.m, ptr);
            let addr = emit(b, id, "Advance", ptr, 0, args);
            return addPlace(b, Place("deref", ty.element, id, ty.kind == "ptr", 0, 0, addr, 0));
        }
        if (kind == "MemberExpr" && promotedAllocation(b, a.bindings.getOr(object, 0))) {
            base = b.m.roots.getOr(a.bindings.getOr(object, 0), 0);
        } else if (kind == "MemberExpr" && pointerBase(a.types.getOr(object, "")) != "") {
            let input = expression(b, object);
            if (input == 0) { return 0; }
            let pointer = valueAt(b.m, input);
            let ptr = typeAt(b.m, pointer.ty);
            base = addPlace(b, Place("deref", ptr.element, object, ptr.kind == "ptr", 0, 0, input, 0));
        } else { base = location(b, object); }
        if (base == 0) { return 0; }
        let parent = placeAt(b.m, base);
        let info = typeAt(b.m, parent.ty);
        if (kind == "IndexExpr") {
            if (info.kind != "array") { return fail(b, id, "Expected typed array"); }
            let coords = makeIRIds();
            let node = astNode(t, id);
            for (let i = 0; i < node.count; i++) {
                let item = astAt(t, id, i);
                if (item.field == "indices") { coords.push(expression(b, item.child)); }
            }
            let index = coords.getOr(0, 0);
            if (coords.size() > 1) { index = emit(b, id, "coordinates", resolveType(b.m, a, id, "Int"), 0, coords); }
            let result = resolveType(b.m, a, id, a.types.getOr(id, ""));
            return addPlace(b, Place("index", result, id, parent.writable || heapArray(info.name), 0, base, index, 0));
        }
        let decl = a.bindings.getOr(childOf(t, id, "member"), 0);
        for (let i = 0; i < info.fields.size(); i++) {
            let f = info.fields.getOr(i, IRField(0, "", 0));
            if (f.decl == decl) {
                let writable = parent.writable && kindOf(t, childOf(t, decl, "type")) != "ConstType";
                return addPlace(b, Place("field", f.ty, id, writable, decl, base, 0, i));
            }
        }
        return fail(b, id, "Field does not belong to " + info.name);
    }
    // A projection on a constructor or call may read a temporary, never write it.
    let input = expression(b, id);
    if (input == 0) { return 0; }
    let value = valueAt(b.m, input);
    return addPlace(b, Place("temporary", value.ty, id, false, 0, 0, input, 0));
}

@private func update(b: Builder, id: Int, post: Bool) -> Int {
    let t = b.a.tree;
    let target = childOf(t, id, "target");
    let step = post || kindOf(t, id) == "UnaryExpr";
    if (step) { target = childOf(t, id, "operand"); }
    let p = location(b, target);
    if (p == 0) { return 0; }
    let dest = placeAt(b.m, p);
    if (!dest.writable) { return fail(b, id, "Cannot store into read-only place"); }
    let op = textOf(t, id, "op");
    let args = makeIRIds();
    if (op != "=") {
        args.push(emit(b, target, "load", dest.ty, 0, makeIRIds(), p));
    }
    let selected = b.a.bindings.getOr(id, 0);
    let rhs = 0;
    if (kindOf(t, selected) == "FunctionDecl") {
        args.push(expression(b, childOf(t, id, "value")));
        let call = emit(b, id, "call", dest.ty, selected, args);
        args = makeIRIds();
        args.push(call);
        return emit(b, id, "store", dest.ty, 0, args, p);
    }
    let item = typeAt(b.m, dest.ty);
    let rhsType = dest.ty;
    if (op != "=" && pointerBase(item.name) != "") { rhsType = resolveType(b.m, b.a, id, "Int"); }
    if (step) { rhs = emit(b, id, "literal", rhsType, 0, makeIRIds(), 0, 1); }
    else { rhs = operand(b, childOf(t, id, "value"), rhsType); }
    if (rhs == 0 || !args.push(rhs)) { return 0; }
    if (op != "=") {
        let operation = op[0:len(op) - 1];
        if (pointerBase(item.name) != "") {
            if (operation == "+") { operation = "Advance"; } else { operation = "Retreat"; }
        }
        let result = emit(b, id, operation, dest.ty, 0, args);
        args = makeIRIds();
        args.push(result);
    }
    if (post) { return emit(b, id, "postStore", dest.ty, 0, args, p); }
    return emit(b, id, "store", dest.ty, 0, args, p);
}

// Materialize values, never their original calls. Aggregate elements are
// stored in source order for arrays and by field declaration for records.
@private func constantValue(b: Builder, id: Int, value: RuleValue) -> Int {
    let args = makeIRIds();
    let ty = resolveType(b.m, b.a, id, value.kind);
    if (value.kind == "Int" || value.kind == "Bool") {
        return emit(b, id, "literal", ty, 0, args, 0, Int64(value.number));
    }
    if (value.kind == "String") {
        let index = b.m.strings.size();
        if (!b.m.strings.push(value.text)) { return fail(b, id, "Cannot allocate string"); }
        return emit(b, id, "string", ty, 0, args, 0, Int64(index));
    }
    let info = typeAt(b.m, ty);
    if (info.kind == "enum" && value.text == "enum" && kindOf(b.a.tree, value.number) == "EnumCase") {
        return emit(b, id, "literal", ty, 0, args, 0, b.a.names.numbers.getOr(value.number, Int64(0)));
    }
    let values = b.a.meta.objects.getOr(value.number, makeFolded());
    if (info.kind == "record") {
        for (let i = 0; i < info.fields.size(); i++) {
            let field = info.fields.getOr(i, IRField(0, "", 0));
            args.push(constantValue(b, id, values.getOr(field.decl, RuleValue("", "", 0))));
        }
        return emit(b, id, "construct", ty, info.decl, args);
    }
    if (info.kind == "array") { return constantArray(b, id, ty, values, 0, values.size()); }
    return fail(b, id, "Unsupported constant type: " + value.kind);
}

@private func constantArray(b: Builder, id: Int, ty: Int, values: Folded, start: Int, count: Int) -> Int {
    let info = typeAt(b.m, ty);
    if (info.kind != "array") { return constantValue(b, id, values.getOr(start, RuleValue("", "", 0))); }
    let args = makeIRIds();
    for (let i = 0; i < info.extent; i++) {
        let width = count / info.extent;
        args.push(constantArray(b, id, info.element, values, start+i*width, width));
    }
    return emit(b, id, "array", ty, 0, args);
}

@private func expression(b: Builder, id: Int) -> Int {
    if (b.a.meta.ir.nodes.contains(id)) {
        let handle = b.a.meta.ir.nodes.getOr(id, emptyHandle());
        if (handle.op == "function") {
            return emit(b, id, "closure", resolveType(b.m, b.a, id, handle.ty), handle.target, makeIRIds());
        }
    }
    if (b.a.meta.ir.evaluations.contains(id)) {
        let input = expression(b, b.a.meta.ir.evaluations.getOr(id, 0));
        if (input == 0) { return 0; }
        let args = makeIRIds();
        args.push(input);
        let operandValue = valueAt(b.m, input);
        return emit(b, id, "evaluate", operandValue.ty, 0, args);
    }
    if (b.patches.contains(id)) {
        let replacement = b.patches.getOr(id, 0);
        let kind = kindOf(b.a.tree, replacement);
        if (kind == "IntLiteral" || kind == "BoolLiteral") {
            let literal = astGet(b.a.tree, replacement, "value");
            return emit(b, id, "literal", resolveType(b.m, b.a, id, b.a.types.getOr(id, "")), 0, makeIRIds(), 0, literal.number);
        }
        if (b.activePatches.contains(id)) { return fail(b, id, "Cyclic IR replacement"); }
        b.activePatches.put(id, replacement);
        let value = expression(b, replacement);
        b.activePatches.erase(id);
        return value;
    }
    if (b.a.meta.ir.values.contains(id)) {
        let number = Int64(b.a.meta.ir.values.getOr(id, 0));
        return emit(b, id, "literal", resolveType(b.m, b.a, id, b.a.types.getOr(id, "")), 0, makeIRIds(), 0, number);
    }
    let end = b.a.meta.edits.getOr(id, 0);
    if (end == 0) { return originalExpression(b, id); }
    let ops = b.a.meta.operations;
    let empty = SemanticOp("", 0, 0, 0, 0, 0);
    let finalOp = ops.getOr(end - 1, empty);
    let ty = resolveType(b.m, b.a, id, b.a.types.getOr(id, ""));
    let values = makeIRIds();
    let input = 0;

    for (let i = finalOp.base; i < end; i++) {
        let op = ops.getOr(i, empty);
        let args = makeIRIds();
        if (op.op == "Int" || op.op == "Bool") {
            values.push(emit(b, id, "literal", ty, 0, args, 0, Int64(op.x)));
        } else {
            if ((op.x == id || op.y == id) && input == 0) { input = originalExpression(b, id); }
            let x = input;
            let y = input;
            if (op.x > 0 && op.x != id) { x = operand(b, op.x, ty); }
            if (op.y > 0 && op.y != id) { y = operand(b, op.y, ty); }
            if (op.x < 0) { x = values.getOr(-op.x - 1, 0); }
            if (op.y < 0) { y = values.getOr(-op.y - 1, 0); }
            if (x == 0 || y == 0) { return fail(b, id, "Invalid semantic IR handle"); }
            args.push(x);
            args.push(y);
            values.push(emit(b, id, op.op, ty, 0, args));
        }
    }
    return values.getOr(values.size() - 1, 0);
}

@private func originalExpression(b: Builder, id: Int) -> Int {
    let a = b.a;
    let t = a.tree;
    let kind = kindOf(t, id);
    let args = makeIRIds();
    let folded = a.meta.folded.getOr(id, RuleValue("", "", 0));
    if (folded.kind != "") { return constantValue(b, id, folded); }
    if (kind == "BlockExpr") {
        let body = childOf(t, id, "body");
        let block = astNode(t, body);
        let fn = Function(0, "", 0, makeIRFields(), makeIRIds());
        for (let i = 0; i < block.count; i++) {
            let item = astAt(t, body, i);
            let stmt = item.child;
            if (kindOf(t, stmt) == "DeferStmt") {
                let target = childOf(t, childOf(t, stmt, "action"), "target");
                let decl = a.bindings.getOr(target, 0);
                if (kindOf(t, childOf(t, decl, "initializer")) != "NewExpr") {
                    return fail(b, stmt, "Expected deferred deletion of a local allocation");
                }
                continue;
            }
            let v = statement(b, fn, stmt);
            if (v == 0) { return 0; }
            args.push(v);
        }
        let result = expression(b, childOf(t, id, "result"));
        if (args.size() == 0 || result == 0) { return result; }
        args.push(result);
        let last = valueAt(b.m, result);
        return emit(b, id, "valueBlock", last.ty, 0, args);
    }
    let binding = a.bindings.getOr(id, 0);
    if (a.names.numbers.contains(id) || kindOf(t, binding) == "EnumCase") {
        let source = id;
        if (kindOf(t, binding) == "EnumCase") { source = binding; }
        return emit(b, id, "literal", resolveType(b.m, a, id, a.types.getOr(id, "")), 0, args, 0, a.names.numbers.getOr(source, Int64(0)));
    }
    if (kind == "Identifier" && kindOf(t, binding) == "ConstDecl" && !b.m.roots.contains(binding)) {
        let init = childOf(t, binding, "initializer");
        let k = kindOf(t, init);
        if (kindOf(t, a.bindings.getOr(init, 0)) == "EnumCase" || k == "IntLiteral" || k == "BoolLiteral") { return expression(b, init); }
        return fail(b, id, "Unsupported global constant initializer");
    }
    if (kind == "MatchExpr") {
        return matchValue(b, Function(0, "", 0, makeIRFields(), makeIRIds()), id, false);
    }
    if (kind == "FloatLiteral") {
        let index = b.m.strings.size();
        if (!b.m.strings.push(textOf(t, id, "spelling"))) { return fail(b, id, "Cannot allocate float literal"); }
        return emit(b, id, "float", resolveType(b.m, a, id, a.types.getOr(id, "")), 0, args, 0, Int64(index));
    }
    if (kind == "LambdaExpr" || (kind == "Identifier" && kindOf(t, binding) == "FunctionDecl")) {
        if (kind == "LambdaExpr") { binding = id; }
        let slots = a.captures.getOr(id, makeSymbols());
        for (let i = 0; i < slots.size(); i++) {
            let root = b.m.roots.getOr(slots.getOr(i, 0), 0);
            if (root == 0) { return fail(b, id, "Missing capture binding"); }
            let loc = placeAt(b.m, root);
            args.push(emit(b, id, "load", loc.ty, 0, makeIRIds(), root));
        }
        return emit(b, id, "closure", resolveType(b.m, a, id, a.types.getOr(id, "")), binding, args);
    }
    if (kind == "CallExpr") { return call(b, id); }
    if (kind == "Identifier" && promotedAllocation(b, binding)) {
        let root = b.m.roots.getOr(binding, 0);
        let ptr = resolveType(b.m, a, id, a.types.getOr(id, ""));
        return emit(b, id, "addressOf", ptr, 0, args, root);
    }
    if (kind == "NewExpr" || kind == "NewRows") {
        let ty = resolveType(b.m, a, id, a.types.getOr(id, ""));
        let pointer = typeAt(b.m, ty);
        if (kind == "NewExpr" && pointer.kind == "ptr") {
            let element = typeAt(b.m, pointer.element);
            if (element.kind == "record") {
                return directCall(b, id, "NewExpr", ty, element.decl, element.fields);
            }
        }
        let node = astNode(t, id);
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.field != "type") { args.push(expression(b, item.child)); }
        }
        return emit(b, id, kind, ty, 0, args);
    }
    if (kind == "AssignExpr" || kind == "PostfixExpr") { return update(b, id, kind == "PostfixExpr"); }
    if (kind == "MemberExpr" || kind == "IndexExpr" || kind == "Identifier" ||
        (kind == "UnaryExpr" && textOf(t, id, "op") == "*")) {
        let p = location(b, id);
        if (p == 0) { return 0; }
        let place = placeAt(b.m, p);
        return emit(b, id, "load", place.ty, 0, args, p);
    }
    // The Slice operation in scalar SSA only implements string slicing.
    if (kind == "SliceExpr" && a.types.getOr(id, "") != "String") {
        return fail(b, id, "Array slice lowering is not supported");
    }
    let ty = resolveType(b.m, a, id, a.types.getOr(id, ""));
    if (kind == "IfExpr") {
        let taken = typeTest(a, childOf(t, id, "condition"));
        if (taken == 1) { return operand(b, childOf(t, id, "thenValue"), ty); }
        if (taken == 0) { return operand(b, childOf(t, id, "elseValue"), ty); }
        args.push(expression(b, childOf(t, id, "condition")));
        args.push(operand(b, childOf(t, id, "thenValue"), ty));
        args.push(operand(b, childOf(t, id, "elseValue"), ty));
        return emit(b, id, "select", ty, 0, args);
    }
    if (kind == "SliceExpr") {
        args.push(expression(b, childOf(t, id, "object")));
        let lo = childOf(t, id, "lower");
        let hi = childOf(t, id, "upper");
        if (lo == 0) { args.push(emit(b, id, "literal", resolveType(b.m, a, id, "Int"), 0, makeIRIds())); }
        else { args.push(expression(b, lo)); }
        if (hi != 0) { args.push(expression(b, hi)); }
        return emit(b, id, "Slice", ty, 0, args);
    }
    if (kind == "ListNode") {
        let array = typeAt(b.m, ty);
        let node = astNode(t, id);
        let dims = axes(arrayShape(array.name));
        if (array.kind != "array" || toString(node.count) != dims.getOr(0, "")) {
            return fail(b, id, "Invalid array shape");
        }
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            let element = 0;
            if (dims.size() > 1) { element = expression(b, item.child); }
            else { element = operand(b, item.child, array.element); }
            if (element == 0 || !args.push(element)) { return 0; }
        }
        return emit(b, id, "array", ty, 0, args);
    }
    if (kind == "UnaryExpr") {
        let op = textOf(t, id, "op");
        let input = childOf(t, id, "operand");
        if (op == "++" || op == "--") { return update(b, id, false); }
        if (kindOf(t, binding) == "FunctionDecl") {
            args.push(expression(b, input));
            return emit(b, id, "call", ty, binding, args);
        }
        if (op == "!" || op == "-" || op == "+" || op == "~") {
            let x = expression(b, input);
            if (x == 0 || !args.push(x)) { return 0; }
            return emit(b, id, "unary" + op, ty, 0, args);
        }
        if (op == "&" || op == "ref" || op == "mut ref") {
            let p = location(b, input);
            if (p == 0) { return 0; }
            let place = placeAt(b.m, p);
            if (op == "&") {
                let ptr = typeAt(b.m, ty);
                if (place.ty != ptr.element || (ptr.kind == "ptr" && !place.writable)) {
                    return fail(b, id, "Invalid address operand");
                }
                return emit(b, id, "addressOf", ty, 0, args, p);
            }
            let loaded = emit(b, id, "load", place.ty, 0, makeIRIds(), p);
            return loaded;
        }
    }
    if (kind == "StringLiteral") {
        let index = b.m.strings.size();
        if (!b.m.strings.push(textOf(t, id, "value"))) { return fail(b, id, "Cannot allocate string"); }
        return emit(b, id, "string", ty, 0, args, 0, Int64(index));
    }
    if (kind == "IntLiteral" || kind == "BoolLiteral") {
        let v = astGet(t, id, "value");
        return emit(b, id, "literal", ty, 0, args, 0, v.number);
    }
    if (kind == "NullLiteral") {
        let pointer = typeAt(b.m, ty);
        if (pointer.kind != "ptr" && pointer.kind != "constptr") { return fail(b, id, "Expected pointer type"); }
        return emit(b, id, "null", ty, 0, args);
    }
    if (kind == "BinaryExpr") {
        let tested = typeTest(a, id);
        if (tested >= 0) {
            return emit(b, id, "literal", resolveType(b.m, a, id, "Bool"), 0, args, 0, Int64(tested));
        }
        let left = childOf(t, id, "left");
        let right = childOf(t, id, "right");
        let op = textOf(t, id, "op");
        if (kindOf(t, binding) == "FunctionDecl") {
            args.push(expression(b, left));
            args.push(expression(b, right));
            return emit(b, id, "call", ty, binding, args);
        }
        if (op == "-" && pointerBase(a.types.getOr(left, "")) != "" && pointerBase(a.types.getOr(right, "")) != "") {
            args.push(expression(b, left));
            args.push(expression(b, right));
            return emit(b, id, "PointerDiff", ty, 0, args);
        }
        if (pointerBase(a.types.getOr(id, "")) != "") {
            args.push(expression(b, left));
            args.push(expression(b, right));
            let action = "Advance";
            if (op == "-") { action = "Retreat"; }
            else if (a.types.getOr(left, "") == "Int") { action = "OffsetFirst"; }
            return emit(b, id, action, ty, 0, args);
        }
        if (op == "<" || op == ">" || op == "<=" || op == ">=" || op == "==" || op == "!=" ||
            op == "&&" || op == "||") {
            if (a.types.getOr(left, "") == "Int64" || a.types.getOr(right, "") == "Int64") {
                let wide = resolveType(b.m, a, id, "Int64");
                args.push(operand(b, left, wide));
                args.push(operand(b, right, wide));
                return emit(b, id, op, ty, 0, args);
            }
            let x = expression(b, left);
            let y = expression(b, right);
            if (x == 0 || y == 0) { return 0; }
            let lhs = valueAt(b.m, x);
            let rhs = valueAt(b.m, y);
            if (lhs.ty != rhs.ty && kindOf(t, right) == "IntLiteral" && numericWidth(a.types.getOr(left, "")) > 0) { y = operand(b, right, lhs.ty); }
            else if (lhs.ty != rhs.ty && kindOf(t, left) == "IntLiteral" && numericWidth(a.types.getOr(right, "")) > 0) { x = operand(b, left, rhs.ty); }
            else if (lhs.ty != rhs.ty) { return fail(b, id, "Mixed comparison types in Typed IR"); }
            args.push(x);
            args.push(y);
            return emit(b, id, op, ty, 0, args);
        }
        if (op == "+" || op == "-" || op == "*" || op == "/" || op == "%" ||
            op == "&" || op == "|" || op == "^" || op == "<<" || op == ">>") {
            let x = operand(b, left, ty);
            let y = operand(b, right, ty);
            if (x == 0 || y == 0) { return 0; }
            args.push(x);
            args.push(y);
            return emit(b, id, op, ty, 0, args);
        }
        return fail(b, id, "Unsupported scalar operator " + op);
    }
    return fail(b, id, "Unsupported Typed IR expression: " + kind);
}

@private func signature(b: Builder, id: Int) -> Bool {
    let t = b.a.tree;
    let name = signatureType(b.a, id, "result");
    if (kindOf(t, id) == "LambdaExpr") {
        let parts = fnParts(b.a.types.getOr(id, ""));
        name = parts.getOr(parts.size() - 1, "");
    } else if (specialized(b.a, id) && b.a.types.contains(id)) {
        name = b.a.types.getOr(id, name);
    } else if (genericFunction(b.a, id) && !specialized(b.a, id)) {
        return fail(b, id, "Unspecialized generic: " + declName(t, id)) == 0;
    }
    let result = resolveType(b.m, b.a, id, name);
    if (result == 0) { return false; }
    let fn = Function(id, declName(t, id), result, makeIRFields(), makeIRIds());
    let params = parameters(t, id);
    for (let i = 0; i < params.size(); i++) {
        let p = params.getOr(i, 0);
        if (annotation(t, p, "type") == "Type" && !b.a.names.metadata.contains(id)) { continue; }
        let declared = b.a.types.getOr(p, annotation(t, p, "type"));
        let mode = borrowMode(t, childOf(t, p, "type"));
        if (mode != "") {
            declared = "*" + declared;
            if (mode == "ref") { declared = "*const " + b.a.types.getOr(p, annotation(t, p, "type")); }
        }
        let ty = resolveType(b.m, b.a, p, declared);
        if (ty == 0 || !fn.params.push(IRField(p, declName(t, p), ty))) { return false; }
        b.m.symbols.put(p, ty);
        if (rootPlace(b, p, ty, "parameter", mode == "mut ref") == 0) { return false; }
        if (heapArray(b.a.types.getOr(p, ""))) { b.bodies.put(p, childOf(t, id, "body")); }
    }
    b.m.symbols.put(id, result);
    b.signatures.put(id, b.m.functions.size());
    return b.m.functions.push(fn);
}

// Exhaustiveness is checked by B6. The last arm needs no comparison.
@private func matchValue(b: Builder, fn: Function, id: Int, blocks: Bool) -> Int {
    let t = b.a.tree;
    let args = makeIRIds();
    let name = b.a.types.getOr(id, "Void");
    if (blocks) { name = "Void"; }
    let ty = resolveType(b.m, b.a, id, name);
    args.push(expression(b, childOf(t, id, "subject")));
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let arm = astAt(t, id, i);
        if (arm.field != "arms") { continue; }
        if (i + 1 < node.count) { args.push(expression(b, childOf(t, arm.child, "pattern"))); }
        if (blocks) { args.push(statement(b, fn, childOf(t, arm.child, "body"))); }
        else { args.push(operand(b, childOf(t, arm.child, "result"), ty)); }
    }
    return emit(b, id, "match", ty, 0, args);
}

@private func staticTypeName(a: Analysis, id: Int) -> String {
    let t = a.tree;
    if (kindOf(t, id) != "Identifier") { return ""; }
    let decl = a.bindings.getOr(id, 0);
    if (decl != 0 && kindOf(t, decl) == "Parameter" && annotation(t, decl, "type") == "Type") {
        let bound = a.types.getOr(decl, "");
        if (bound != "" && bound != "Type") { return bound; }
        return declName(t, decl);
    }
    if (decl != 0) { return ""; }
    return canonicalType(textOf(t, id, "name"));
}

@private func typeTest(a: Analysis, id: Int) -> Int {
    let t = a.tree;
    if (kindOf(t, id) != "BinaryExpr") { return -1; }
    if (a.names.numbers.contains(id)) { return Int(a.names.numbers.getOr(id, Int64(0))); }
    let op = textOf(t, id, "op");
    if (op != "==" && op != "!=") { return -1; }
    let x = staticTypeName(a, childOf(t, id, "left"));
    let y = staticTypeName(a, childOf(t, id, "right"));
    if (x == "" || y == "") { return -1; }
    if ((x == y) == (op == "==")) { return 1; }
    return 0;
}

@private func terminates(b: Builder, id: Int) -> Bool {
    if (id == 0) { return false; }
    let v = valueAt(b.m, id);
    if (v.op == "return" || v.op == "BreakStmt" || v.op == "ContinueStmt") { return true; }
    if (v.op == "block" || v.op == "valueBlock") {
        if (v.operands.size() == 0) { return false; }
        return terminates(b, v.operands.getOr(v.operands.size() - 1, 0));
    }
    if (v.op == "IfStmt") {
        if (v.operands.size() < 3) { return false; }
        return terminates(b, v.operands.getOr(1, 0)) && terminates(b, v.operands.getOr(2, 0));
    }
    return false;
}

@private func statement(b: Builder, fn: Function, id: Int) -> Int {
    let t = b.a.tree;
    let kind = kindOf(t, id);
    let args = makeIRIds();
    if (kind == "ForEachStmt") {
        let expanded = b.a.meta.ir.fieldLoops.getOr(id, 0);
        if (expanded == 0) { return fail(b, id, "Missing field specialization"); }
        return statement(b, fn, expanded);
    }
    let initId = childOf(t, id, "initializer");
    if (kind == "ExprStmt") { initId = childOf(t, id, "expression"); }
    if (initId != 0 && b.a.meta.ir.nodes.contains(initId)) {
        let ty = b.a.types.getOr(initId, "");
        let handle = b.a.meta.ir.nodes.getOr(initId, emptyHandle());
        if (ty == "IRNode" || ty == "FunctionBuilder" || handle.op == "function") {
            return emit(b, id, "block", resolveType(b.m, b.a, id, "Void"), 0, args);
        }
    }
    let action = id;
    if (kind == "DeferStmt") { action = childOf(t, id, "action"); }
    if (kindOf(t, action) == "DeleteArrayStmt") {
        args.push(expression(b, childOf(t, action, "target")));
        let freed = emit(b, action, "freeArray", resolveType(b.m, b.a, action, "Int"), 0, args);
        let cleanup = makeIRIds();
        cleanup.push(freed);
        let op = "discard";
        if (kind == "DeferStmt") { op = "defer"; }
        return emit(b, id, op, resolveType(b.m, b.a, id, "Void"), 0, cleanup);
    }
    if (kind == "MatchStmt") { return matchValue(b, fn, id, true); }
    if (kindOf(t, action) == "DeleteStmt") {
        let target = childOf(t, action, "target");
        let pointer = typeAt(b.m, resolveType(b.m, b.a, target, b.a.types.getOr(target, "")));
        let element = typeAt(b.m, pointer.element);
        if (pointer.kind == "ptr" && element.kind != "union") {
            args.push(expression(b, target));
            let freed = emit(b, action, "free", resolveType(b.m, b.a, action, "Void"), 0, args);
            let cleanup = makeIRIds();
            cleanup.push(freed);
            let op = "discard";
            if (kind == "DeferStmt") { op = "defer"; }
            return emit(b, id, op, resolveType(b.m, b.a, id, "Void"), 0, cleanup);
        }
        let decl = b.a.bindings.getOr(target, 0);
        if (kindOf(t, childOf(t, decl, "initializer")) != "NewExpr") { return fail(b, id, "Expected local union allocation"); }
        return emit(b, id, "block", resolveType(b.m, b.a, id, "Void"), 0, args);
    }
    if (kind == "DeferStmt") {
        args.push(expression(b, childOf(t, childOf(t, id, "action"), "expression")));
        return emit(b, id, "defer", resolveType(b.m, b.a, id, "Void"), 0, args);
    }
    if (kind == "ExprStmt") {
        let v = expression(b, childOf(t, id, "expression"));
        if (v == 0 || !args.push(v)) { return 0; }
        return emit(b, id, "discard", resolveType(b.m, b.a, id, "Void"), 0, args);
    }
    if (kind == "Block") {
        let node = astNode(t, id);
        for (let i = 0; i < node.count; i++) {
            let child = astAt(t, id, i);
            let v = statement(b, fn, child.child);
            if (v == 0 || !args.push(v)) { return 0; }
            if (terminates(b, v)) { break; }
        }
        return emit(b, id, "block", resolveType(b.m, b.a, id, "Void"), 0, args);
    }
    if (kind == "BreakStmt" || kind == "ContinueStmt") {
        return emit(b, id, kind, resolveType(b.m, b.a, id, "Void"), 0, args);
    }
    if (kind == "IfStmt" || kind == "WhileStmt" || kind == "ForStmt" || kind == "DoWhileStmt" || kind == "DoUntilStmt") {
        if (kind == "IfStmt") {
            let taken = typeTest(b.a, childOf(t, id, "condition"));
            if (taken == 1) { return statement(b, fn, childOf(t, id, "thenBranch")); }
            if (taken == 0) {
                let other = childOf(t, id, "elseBranch");
                if (other != 0) { return statement(b, fn, other); }
                return emit(b, id, "block", resolveType(b.m, b.a, id, "Void"), 0, args);
            }
        }
        if (kind == "ForStmt") { args.push(statement(b, fn, childOf(t, id, "init"))); }
        if (kind != "DoWhileStmt" && kind != "DoUntilStmt") { args.push(expression(b, childOf(t, id, "condition"))); }
        if (kind == "IfStmt") {
            args.push(statement(b, fn, childOf(t, id, "thenBranch")));
            let other = childOf(t, id, "elseBranch");
            if (other != 0) { args.push(statement(b, fn, other)); }
        } else {
            args.push(statement(b, fn, childOf(t, id, "body")));
            if (kind == "ForStmt") { args.push(expression(b, childOf(t, id, "step"))); }
            if (kind == "DoWhileStmt" || kind == "DoUntilStmt") { args.push(expression(b, childOf(t, id, "condition"))); }
        }
        return emit(b, id, kind, resolveType(b.m, b.a, id, "Void"), 0, args);
    }
    if (kind == "ReturnStmt") {
        let site = childOf(t, id, "value");
        if (site != 0) {
            let v = operand(b, site, fn.result);
            if (v == 0 || !args.push(v)) { return 0; }
        }
        return emit(b, id, "return", fn.result, fn.decl, args);
    }
    if (kind == "MoveDecl") {
        let ty = resolveType(b.m, b.a, id, b.a.types.getOr(id, ""));
        if (ty == 0) { return 0; }
        let v = operand(b, childOf(t, id, "value"), ty);
        if (v == 0 || !args.push(v)) { return 0; }
        b.m.symbols.put(id, ty);
        let p = rootPlace(b, id, ty, "local", true);
        if (p == 0) { return 0; }
        return emit(b, id, "init", ty, id, args, p);
    }
    if (kind == "MoveStmt") {
        let p = location(b, childOf(t, id, "target"));
        if (p == 0) { return 0; }
        let dest = placeAt(b.m, p);
        let v = operand(b, childOf(t, id, "value"), dest.ty);
        if (v == 0 || !args.push(v)) { return 0; }
        return emit(b, id, "store", dest.ty, 0, args, p);
    }
    if (kind == "VarDecl" || kind == "ConstDecl") {
        let init = childOf(t, id, "initializer");
        if (b.a.meta.folded.contains(id) || (init == 0 && b.a.meta.typeOnly.contains(id))) {
            return emit(b, id, "block", resolveType(b.m, b.a, id, "Void"), 0, args);
        }

        if (startsWith(b.a.types.getOr(id, ""), "[]")) {
            let slice = arrayView(b, init);
            if (slice.root == 0) { return 0; }
            let setup = slice.setup;
            slice.setup = 0;
            if (!b.views.put(id, slice)) { return fail(b, id, "Cannot register array slice"); }
            if (setup != 0) { return setup; }
            return emit(b, id, "block", resolveType(b.m, b.a, id, "Void"), 0, args);
        }
        let ty = resolveType(b.m, b.a, id, b.a.types.getOr(id, ""));
        if (ty == 0) { return 0; }
        if (init == 0 && trackedLength(b.a.types.getOr(id, "")) > 0) {
            let info = typeAt(b.m, ty);
            let element = arrayElement(info.name);
            if (element != "Int" && element != "Bool") { return fail(b, id, "Unsupported uninitialized array"); }
            args.push(emit(b, id, "emptyArray", ty, 0, makeIRIds()));
        } else if (init != 0) {
            let v = 0;
            if (kindOf(t, init) == "NewExpr" && childOf(t, init, "dimensions") == 0) {
                let ptr = typeAt(b.m, ty);
                let element = typeAt(b.m, ptr.element);
                if (element.kind == "union") {
                    v = unionValue(b, init, ptr.element);
                } else {
                    ty = ptr.element;
                    let input = childOf(t, init, "arguments");
                    if (b.a.bindings.getOr(init, 0) == element.decl && element.kind == "record") {
                        v = directCall(b, init, "construct", ty, element.decl, element.fields);
                    } else if (input == 0) {
                        v = emit(b, init, "literal", ty, 0, makeIRIds());
                    } else { v = operand(b, input, ty); }
                }
            } else { v = operand(b, init, ty); }
            if (v == 0 || !args.push(v)) { return 0; }
        }
        b.m.symbols.put(id, ty);
        let writable = kind == "VarDecl" && kindOf(t, childOf(t, id, "type")) != "ConstType";
        if (heapArray(b.a.types.getOr(id, ""))) { b.bodies.put(id, childOf(t, fn.decl, "body")); }
        let p = rootPlace(b, id, ty, "local", writable);
        if (p == 0) { return 0; }
        return emit(b, id, "init", ty, id, args, p);
    }
    return fail(b, id, "Unsupported Typed IR statement: " + kind);
}

// Draft handles are compile-time identities. Materialize them into the same
// places, values and functions used by ordinary checked definitions.
@private func generatedSignature(b: Builder, site: Int) -> Bool {
    let nodes = b.a.meta.ir.nodes;
    let ref = nodes.getOr(site, emptyHandle());
    let def = nodes.getOr(ref.owner, emptyHandle());
    let params = makeIRFields();
    let result = 0;
    if (def.owner == 0) {
        let index = b.signatures.getOr(def.target, -1);
        if (index < 0) { fail(b, site, "Missing reflected definition"); return false; }
        let original = b.m.functions.getOr(index, Function(0, "", 0, params, makeIRIds()));
        params = original.params;
        result = original.result;
    } else {
        let draft = nodes.getOr(def.owner, emptyHandle());
        result = resolveType(b.m, b.a, site, draft.ty);
        for (let i = 0; i < draft.args.size(); i++) {
            let key = draft.args.getOr(i, 0);
            let h = nodes.getOr(key, emptyHandle());
            if (h.op != "parameter") { continue; }
            let ty = resolveType(b.m, b.a, site, h.ty);
            if (rootPlace(b, key, ty, "parameter", false) == 0) { return false; }
            b.m.symbols.put(key, ty);
            params.push(IRField(key, "$arg" + toString(i), ty));
        }
    }
    b.signatures.put(site, b.m.functions.size());
    b.m.symbols.put(site, result);
    return result != 0 && b.m.functions.push(Function(site, "$generated" + toString(site), result, params, makeIRIds()));
}

@private func generatedValue(b: Builder, id: Int, depth: Int = 0) -> Int {
    if (depth > 128 || b.m.values.size() > 100000) { return fail(b, id, "IR expansion limit exceeded"); }
    if (b.patches.contains(id)) {
        if (b.activePatches.contains(id)) { return fail(b, id, "Cyclic IR replacement"); }
        let replacement = b.patches.getOr(id, 0);
        b.activePatches.put(id, replacement);
        let value = generatedValue(b, replacement, depth + 1);
        b.activePatches.erase(id);
        return value;
    }
    let h = b.a.meta.ir.nodes.getOr(id, emptyHandle());
    let ty = resolveType(b.m, b.a, id, h.ty);
    let args = makeIRIds();
    if (h.op == "inlineClosure") {
        let factory = expression(b, h.target);
        if (factory == 0) { return 0; }
        args.push(factory);
    }
    if (h.op == "constant") {
        let literal = astGet(b.a.tree, h.target, "value");
        return emit(b, id, "literal", ty, 0, args, 0, literal.number);
    }
    if (h.op == "parameter" || h.op == "local") {
        let root = b.m.roots.getOr(id, 0);
        if (root == 0) { return fail(b, id, "Unbound generated local"); }
        return emit(b, id, "load", ty, 0, args, root);
    }
    for (let i = 0; i < h.args.size(); i++) {
        let input = generatedValue(b, h.args.getOr(i, 0), depth + 1);
        if (input == 0) { return 0; }
        args.push(input);
    }
    if (h.op == "getField" || h.op == "index") {
        let base = valueAt(b.m, args.getOr(0, 0));
        let p = 0;
        if (h.op == "index") {
            p = addPlace(b, Place("index", ty, id, false, 0, base.place, args.getOr(1, 0), 0));
        } else {
            let record = typeAt(b.m, base.ty);
            for (let i = 0; i < record.fields.size(); i++) {
                let field = record.fields.getOr(i, IRField(0, "", 0));
                if (field.decl == h.target) { p = addPlace(b, Place("field", ty, id, false, h.target, base.place, 0, i)); }
            }
        }
        if (p == 0) { return fail(b, id, "Invalid generated place"); }
        return emit(b, id, "load", ty, 0, makeIRIds(), p);
    }
    let op = h.op;
    if (op == "inlineClosure") { return emit(b, id, op, ty, 0, args); }
    if (op == "call" || op == "inline") {
        let target = h.target;
        if (b.a.calls.contains(id)) { target = b.a.bindings.getOr(id, 0); }
        if (!b.signatures.contains(target)) { return fail(b, id, "Missing generated call target"); }
        return emit(b, id, op, ty, target, args);
    } else if (op != "convert" && args.size() == 1) { op = "unary" + op; }
    return emit(b, id, op, ty, h.target, args);
}

@private func generatedBody(b: Builder, fn: Function, draft: IRHandle) -> Bool {
    let nodes = b.a.meta.ir.nodes;
    let blocks = makeBlockStack();
    let body = fn.body;
    let unit = resolveType(b.m, b.a, fn.decl, "Void");
    for (let i = 0; i < draft.args.size(); i++) {
        let id = draft.args.getOr(i, 0);
        let h = nodes.getOr(id, emptyHandle());
        if (h.op == "parameter") { continue; }
        if (h.op == "end") {
            if (blocks.size() == 0) { return false; }
            body = blocks.getOr(blocks.size() - 1, makeIRIds());
            blocks.removeAt(blocks.size() - 1);
            continue;
        }
        let x = h.args.getOr(0, 0);
        let args = makeIRIds();
        if (h.op == "store") { args.push(generatedValue(b, h.args.getOr(1, 0))); }
        else if (x != 0) { args.push(generatedValue(b, x)); }
        let v = 0;
        if (h.op == "local") {
            let ty = resolveType(b.m, b.a, id, h.ty);
            let root = rootPlace(b, id, ty, "local", true);
            b.m.symbols.put(id, ty);
            v = emit(b, id, "init", ty, id, args, root);
        } else if (h.op == "store") {
            let store = emit(b, id, "store", b.m.symbols.getOr(x, 0), 0, args, b.m.roots.getOr(x, 0));
            let items = makeIRIds();
            items.push(store);
            v = emit(b, id, "discard", unit, 0, items);
        } else if (h.op == "emit") { v = emit(b, id, "discard", unit, 0, args); }
        else if (h.op == "ret") { v = emit(b, id, "return", fn.result, fn.decl, args); }
        else if (h.op == "loop" || h.op == "branch") {
            let op = "IfStmt";
            if (h.op == "loop") { op = "WhileStmt"; }
            let inner = makeIRIds();
            args.push(emit(b, id, "block", unit, 0, inner));
            v = emit(b, id, op, unit, 0, args);
            blocks.push(body);
            if (v == 0 || !body.push(v)) { return false; }
            body = inner;
            continue;
        }
        if (v == 0 || !body.push(v)) { return false; }
    }
    return blocks.size() == 0;
}

// Collect signatures before bodies so calls can refer forward and recurse.
func buildTyped(a: Analysis, m: TypedModule) -> Bool {
    if (a.issues.size() != 0 || !declareTypes(m, a)) { return false; }
    let b = Builder(makeTypeIndex(), makeTypeIndex(), a, m, makeTypeIndex(), makeArrayViews(), makeTypeIndex(), makeTypeIndex(), makeTypeIndex());
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (a.names.metadata.contains(fn)) { continue; }
        if (genericFunction(a, fn) && !specialized(a, fn)) { continue; }
        if (!signature(b, fn)) { return false; }
    }
    for (let i = 0; i < a.captures.size(); i++) {
        if (!signature(b, a.captures.keyOr(i, 0))) { return false; }
    }
    let ir = a.meta.ir;
    for (let i = 0; i < ir.functions.size(); i++) {
        if (!generatedSignature(b, ir.functions.getOr(i, 0))) { return false; }
    }
    for (let i = 0; i < m.functions.size(); i++) {
        let fn = m.functions.getOr(i, Function(0, "", 0, makeIRFields(), makeIRIds()));
        let body = childOf(a.tree, fn.decl, "body");
        b.patches.clear();
        if (ir.nodes.contains(fn.decl)) {
            let generated = ir.nodes.getOr(fn.decl, emptyHandle());
            let def = ir.nodes.getOr(generated.owner, emptyHandle());
            for (let j = 0; j < def.args.size(); j += 2) {
                b.patches.put(def.args.getOr(j, 0), def.args.getOr(j + 1, 0));
            }
            if (def.owner != 0) {
                if (!generatedBody(b, fn, ir.nodes.getOr(def.owner, emptyHandle()))) { return false; }
                continue;
            }
            body = childOf(a.tree, def.target, "body");
            b.patches.put(def.target, fn.decl);
        }
        if (body == 0) {
            let result = typeAt(m, fn.result);
            if (fn.name == "main" || (result.name != "Void" && !cAbi(result.name) && !cSignature(result.name)) ||
                (hasModifier(a.tree, fn.decl, "$variadic") && fn.params.size() == 0)) {
                report(a, fn.decl, "Unsupported C function declaration");
                return false;
            }
            for (let j = 0; j < fn.params.size(); j++) {
                let param = fn.params.getOr(j, IRField(0, "", 0));
                let ty = typeAt(m, param.ty);
                if (!cAbi(ty.name) && !cSignature(ty.name)) {
                    report(a, param.decl, "Unsupported C parameter type");
                    return false;
                }
            }
            if (result.name != "Void" && !cAbi(result.name) && !cSignature(result.name)) {
                report(a, fn.decl, "Unsupported C function declaration");
                return false;
            }
            continue;
        }
        if (kindOf(a.tree, fn.decl) == "LambdaExpr" && kindOf(a.tree, body) == "EffectExpr") {
            body = childOf(a.tree, body, "body");
        } else if (kindOf(a.tree, fn.decl) == "LambdaExpr") {
            let args = makeIRIds();
            let result = operand(b, body, fn.result);
            if (result == 0 || !args.push(result)) { return false; }
            if (!fn.body.push(emit(b, body, "return", fn.result, fn.decl, args))) { return false; }
            continue;
        }
        let node = astNode(a.tree, body);
        for (let j = 0; j < node.count; j++) {
            let item = astAt(a.tree, body, j);
            let v = statement(b, fn, item.child);
            if (v == 0 || !fn.body.push(v)) { return false; }
            if (terminates(b, v)) { break; }
        }
    }
    return a.issues.size() == 0 && evaluateFrames(a, m) && checkHeapViews(b);
}
