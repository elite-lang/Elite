import compiler.translater.typed.Build;
import compiler.ir.typed.Module;
import compiler.translater.typed.Types;
import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.source;
import compiler.ir.ssa.Scalar;
import compiler.analysis.dataflow;
import compiler.ir.flow;
import std.strings;

specialize FieldSlots = std.Map(String, Int);

// Source bindings and overload targets use B6 declaration IDs. Field slots are local to one function.
struct Projection {
    let model: Analysis;
    let module: TypedModule;
    let file: SourceFile;
    let events: Events;
    let actions: Symbols;
    let fields: FieldSlots;
    let memory: FieldSlots;
    let layout: StringBuilder;
    let literals: SlotTypes;
    let ids: FieldSlots;
}

@private func emit(p: Projection, id: Int, op: String, arg: Int = 0, high: Int = 0) -> Void {
    let node = astNode(p.model.tree, id);
    let pos = locate(p.file, node.span.begin);
    if (!p.events.push(Event(op, arg, high, FlowLocation(pos.line, pos.column)))) {
        report(p.model, id, "Cannot allocate scalar event");
    }
}

@private func operation(op: String) -> String {
    if (op == "+" || op == "+=" || op == "++") { return "Add"; }
    if (op == "-" || op == "-=" || op == "--") { return "Subtract"; }
    if (op == "*" || op == "*=") { return "Multiply"; }
    if (op == "/" || op == "/=") { return "Divide"; }
    if (op == "%" || op == "%=") { return "Remainder"; }
    if (op == "&" || op == "&=") { return "BitAnd"; }
    if (op == "|" || op == "|=") { return "BitOr"; }
    if (op == "^" || op == "^=") { return "BitXor"; }
    if (op == "<<" || op == "<<=") { return "ShiftLeft"; }
    if (op == ">>" || op == ">>=") { return "ShiftRight"; }
    if (op == "<") { return "Less"; }
    if (op == "<=") { return "LessEqual"; }
    if (op == ">") { return "Greater"; }
    if (op == ">=") { return "GreaterEqual"; }
    if (op == "==") { return "Equal"; }
    if (op == "!=") { return "NotEqual"; }
    return "";
}

// Allocate synthetic bindings outside the AST ID range. Two instances
// of the same record, including nested copies, never share a field slot.
@private func fieldSlot(p: Projection, parent: Int, field: Int) -> Int {
    let key = toString(parent) + "." + toString(field);
    let slot = p.fields.getOr(key, 0);
    if (slot != 0) { return slot; }
    slot = p.model.tree.nodes.size() + 1 + p.fields.size();
    p.fields.put(key, slot);
    return slot;
}

// Resolve the nominal identity in the use site's import scope. Nested
// projections already carry their field type ID from the declaration.
@private func recordInfo(p: Projection, site: Int, name: String, known: Int = 0) -> TypeInfo {
    let key = known;
    if (key == 0) { key = resolveType(p.module, p.model, site, name); }
    let info = typeAt(p.module, key);
    if (info.kind != "record" || info.fields.size() == 0) {
        report(p.model, site, "Expected Int, Int64, Bool, String or nonempty plain record, got " + name);
    }
    return info;
}

// The LLVM memory backend currently supports four-byte Int and Bool cells.
@private func layout(p: Projection, id: Int, ty: String, depth: Int = 0, known: Int = 0) -> String {
    if (ty == "Int") { return "I"; }
    if (ty == "Bool") { return "B"; }
    if (depth >= 64 || depth >= p.model.records.size() || pointerBase(ty) != "") {
        report(p.model, id, "Unsupported addressable type " + ty);
        return "";
    }
    let info = recordInfo(p, id, ty, known);
    let result = "";
    for (let i = 0; i < info.fields.size() && p.model.issues.size() == 0; i++) {
        let field = info.fields.getOr(i, IRField(0, "", 0));
        let child = typeAt(p.module, field.ty);
        result = result + layout(p, id, child.name, depth + 1, field.ty);
        if (len(result) > 1024) { report(p.model, id, "Record exceeds 1024 scalar fields"); }
    }
    return result;
}

@private func memoryTransfer(p: Projection, id: Int, slot: Int, ty: String, op: String) -> Int {
    let shape = layout(p, id, ty);
    for (let i = 0; i < len(shape); i++) {
        let index = i;
        if (op == "write") { index = len(shape) - 1 - i; }
        emit(p, id, "read", slot);
        if (len(shape) > 1) { emit(p, id, "field*" + shape[index:index + 1], index); }
        if (op == "read") { emit(p, id, "Load"); }
        else { emit(p, id, "Store"); }
    }
    return len(shape);
}

// Constructors leave all leaves on the stack in declaration order. Store
// in reverse order so that the entire RHS is evaluated before any mutation.
@private func transfer(p: Projection, id: Int, slot: Int, ty: String, op: String, depth: Int = 0, known: Int = 0) -> Int {
    let a = p.model;
    if (a.issues.size() != 0) { return 0; }
    if ((op == "read" || op == "write") && p.memory.contains(toString(slot))) {
        return memoryTransfer(p, id, slot, ty, op);
    }
    if (pointerBase(ty) != "") {
        if (depth != 0) { report(a, id, "Pointer fields cannot escape into records"); return 0; }
        if (op == "param") { emit(p, id, "param*" + layout(p, id, pointerBase(ty)), slot); }
        else if (op != "width") { emit(p, id, op, slot); }
        return 1;
    }
    if (heapArray(ty)) {
        if (op == "param") { emit(p, id, "paramArray", slot); }
        else if (op == "layout") { p.layout.append("P"); }
        else if (op != "width") { emit(p, id, op, slot); }
        return 1;
    }
    if (arrayElement(ty) != "" && stringCount(ty) == 0) {
        let n = fixedLength(arrayShape(ty));
        let width = 0;
        if (n < 0 || n > 1024 || depth >= 64) { report(a, id, "Unsupported fixed array size"); return 0; }
        for (let i = 0; i < n && a.issues.size() == 0; i++) {
            let index = i;
            if (op == "write") { index = n - i - 1; }
            width += transfer(p, id, fieldSlot(p, slot, -index - 1), arrayElement(ty), op, depth + 1);
            if (width > 1024) { report(a, id, "Array exceeds 1024 scalar fields"); }
        }
        return width;
    }
    if (flowValueType(ty)) {
        if (depth > 0 && ty != "Int" && ty != "Bool" && ty != "String" && ty != "Int64") { report(a, id, "Unsupported function field"); return 0; }
        if (op == "param") { emit(p, id, "param" + ty, slot); }
        else if (op == "layout") {
            let tag = "I";
            if (ty == "Int64") { tag = "L"; }
            if (ty == "Bool") { tag = "B"; }
            if (ty == "String") { tag = "S"; }
            if (!p.layout.append(tag)) { report(a, id, "Cannot allocate result layout"); }
        }
        else if (op != "width") { emit(p, id, op, slot); }
        return 1;
    }
    if (stringCount(ty) > 0 && (op == "read" || op == "write" || op == "discard")) {
        emit(p, id, op, slot);
        return 1;
    }
    let info = recordInfo(p, id, ty, known);
    if (a.issues.size() != 0) { return 0; }
    if (depth >= 64) {
        report(a, id, "Recursive or unsupported record layout: " + ty);
        return 0;
    }
    let count = 0;
    for (let i = 0; i < info.fields.size() && a.issues.size() == 0; i++) {
        let index = i;
        if (op == "write") { index = info.fields.size() - 1 - i; }
        let member = info.fields.getOr(index, IRField(0, "", 0));
        let field = member.decl;
        let fieldType = typeAt(p.module, member.ty);
        let child = 0;
        if (op != "width" && op != "discard" && op != "layout") { child = fieldSlot(p, slot, field); }
        count += transfer(p, id, child, fieldType.name, op, depth + 1, member.ty);
        if (count > 1024) { report(a, id, "Record exceeds 1024 scalar fields"); }
    }
    return count;
}

@private func resultKind(p: Projection, id: Int, ty: String) -> String {
    if (pointerBase(ty) != "") { return "*" + layout(p, id, pointerBase(ty)); }
    if (heapArray(ty)) { return "Array"; }
    if (flowValueType(ty)) { return ty; }
    p.layout.clear();
    transfer(p, id, 0, ty, "layout");
    return "Tuple:" + toString(p.layout);
}

@private func place(p: Projection, key: Int) -> Int {
    let loc = placeAt(p.module, key);
    let id = loc.source;
    let ty = typeAt(p.module, loc.ty);
    if (loc.kind == "local" || loc.kind == "parameter") { return loc.decl; }
    if (loc.kind == "temporary") {
        expression(p, loc.input);
        transfer(p, id, id, ty.name, "write", 0, loc.ty);
        return id;
    }
    if (loc.kind == "deref") {
        expression(p, loc.input);
    } else if (loc.kind == "field") {
        let parent = place(p, loc.base);
        if (!p.memory.contains(toString(parent))) { return fieldSlot(p, parent, loc.decl); }
        emit(p, id, "read", parent);
        let base = placeAt(p.module, loc.base);
        let info = typeAt(p.module, base.ty);
        let offset = 0;
        for (let i = 0; i < loc.field; i++) {
            let member = info.fields.getOr(i, IRField(0, "", 0));
            let fieldType = typeAt(p.module, member.ty);
            offset += len(layout(p, id, fieldType.name, 0, member.ty));
        }
        emit(p, id, "field*" + layout(p, id, ty.name, 0, loc.ty), offset);
    } else { report(p.model, id, "Unsupported array element update"); return 0; }
    emit(p, id, "write", id);
    p.memory.put(toString(id), 1);
    return id;
}

@private func allocateArray(p: Projection, v: Value) -> Void {
    let id = v.source;
    let ty = p.model.types.getOr(id, "");
    if (v.op != "NewRows" && arrayElement(ty) != "Int" && arrayElement(ty) != "Bool") {
        report(p.model, id, "Heap lowering requires Int or Bool elements"); return;
    }
    if (v.op == "NewRows") {
        if (ty != "[[Int;];]" && ty != "[[Bool;];]") { report(p.model, id, "Expected Int or Bool rows"); return; }
        expression(p, v.operands.getOr(0, 0));
        expression(p, v.operands.getOr(1, 0));
        emit(p, id, "ArrayRows");
        return;
    }
    let rank = 0;
    emit(p, id, "int", 1);
    for (let i = 0; i < v.operands.size(); i++) {
        expression(p, v.operands.getOr(i, 0));
        rank++;
        let slot = fieldSlot(p, id, -rank);
        emit(p, id, "write", slot);
        emit(p, id, "read", slot);
        emit(p, id, "ArrayProduct");
    }
    emit(p, id, "int", rank);
    emit(p, id, "ArrayAlloc");
    emit(p, id, "write", id);
    for (let i = 1; i <= rank; i++) {
        emit(p, id, "read", id);
        emit(p, id, "int", i);
        emit(p, id, "read", fieldSlot(p, id, -i));
        emit(p, id, "ArrayStore");
        emit(p, id, "discard");
    }
    emit(p, id, "read", id);
}

// Evaluate each coordinate once, before the RHS. Each fixed subscript
// saves a selector for the corresponding level of the nested value.
struct ArrayPlace {
    let root: Int;
    let heap: Bool;
    let selectors: Symbols;
    let sizes: Symbols;
    let constants: Symbols;
}

@private func arrayPlace(p: Projection, key: Int) -> ArrayPlace {
    let a = p.model;
    let t = a.tree;
    let loc = placeAt(p.module, key);
    let id = loc.source;
    let parent = placeAt(p.module, loc.base);
    let info = typeAt(p.module, parent.ty);
    let ty = info.name;
    let coords = makeIRIds();
    let input = valueAt(p.module, loc.input);
    if (input.op == "coordinates") { coords = input.operands; }
    else { coords.push(loc.input); }
    let count = coords.size();
    let result = ArrayPlace(0, heapArray(ty), makeSymbols(), makeSymbols(), makeSymbols());
    if (parent.kind == "index") {
        let previous = arrayPlace(p, loc.base);
        if (!result.heap) { result = previous; }
        else { accessArray(p, parent.source, previous, false); }
    } else {
        result.root = place(p, loc.base);
        if (result.heap) { emit(p, id, "read", result.root); }
    }
    if (result.heap) {
        result.root = fieldSlot(p, id, 0);
        emit(p, id, "write", result.root);
    }
    let dims = axes(arrayShape(ty));
    let nested = count > 1 && dims.size() == 1;
    let axis = 0;
    let offset = 0;
    for (let i = 0; i < count; i++) {
        let coord = coords.getOr(i, 0);
        let item = valueAt(p.module, coord);
        let extentSize = fixedLength(arrayShape(ty));
        if (!nested && count > 1) { extentSize = fixedLength(dims.getOr(axis, "")); }
        if (!result.heap && offset >= 0) {
            let index = constantInt(t, item.source, a.bindings, a.types);
            if (index.ok) { offset = offset * extentSize + index.value; }
            else { offset = -1; }
        }
        let bound = fieldSlot(p, id, -10000 - axis);
        if (result.heap) {
            emit(p, id, "read", result.root);
            let extent = 0;
            if (count > 1 && !nested) { extent = axis + 1; }
            emit(p, id, "int", extent);
            emit(p, id, "ArrayLoad");
        } else { emit(p, id, "int", extentSize); }
        emit(p, id, "write", bound);
        if (axis > 0 && !nested) {
            emit(p, id, "read", bound);
            emit(p, id, "Multiply");
        }
        expression(p, coord);
        emit(p, id, "read", bound);
        emit(p, id, "ArrayCheck");
        if (axis > 0 && !nested) { emit(p, id, "Add"); }
        axis++;
        if (nested || axis == count) {
            let selector = fieldSlot(p, id, -axis);
            if (result.heap) {
                emit(p, id, "int", dims.size() + 1);
                emit(p, id, "Add");
            }
            emit(p, id, "write", selector);
            if (result.heap && axis < count) {
                emit(p, id, "read", result.root);
                emit(p, id, "read", selector);
                emit(p, id, "ArrayRow");
                emit(p, id, "write", result.root);
            } else {
                result.constants.push(offset);
                offset = 0;
                result.selectors.push(selector);
                result.sizes.push(fixedLength(arrayShape(ty)));
            }
            ty = arrayElement(ty);
        }
    }
    return result;
}

// A balanced choice keeps the CFG nesting logarithmic. At a leaf, update
// only the selected slot in the current state, preserving RHS side effects.
@private func fixedChoice(p: Projection, id: Int, path: ArrayPlace, root: Int, level: Int,
                          lo: Int, hi: Int, store: Bool) -> Void {
    if (hi <= lo || hi > 1024) { report(p.model, id, "Unsupported fixed array size"); return; }
    let known = path.constants.getOr(level, -1);
    if (known >= 0 || hi - lo == 1) {
        let index = lo;
        if (known >= 0) { index = known; }
        let slot = fieldSlot(p, root, -index - 1);
        if (level + 1 < path.sizes.size()) {
            fixedChoice(p, id, path, slot, level + 1, 0, path.sizes.getOr(level + 1, 0), store);
        } else {
            let ty = p.model.types.getOr(id, "");
            if (store) { transfer(p, id, slot, ty, "write"); }
            transfer(p, id, slot, ty, "read");
        }
        return;
    }
    let mid = (lo + hi) / 2;
    emit(p, id, "read", path.selectors.getOr(level, 0));
    emit(p, id, "int", mid);
    emit(p, id, "Less");
    emit(p, id, "if");
    fixedChoice(p, id, path, root, level, lo, mid, store);
    emit(p, id, "else");
    fixedChoice(p, id, path, root, level, mid, hi, store);
    emit(p, id, "end");
}

@private func accessArray(p: Projection, id: Int, path: ArrayPlace, store: Bool) -> Void {
    if (!path.heap) {
        fixedChoice(p, id, path, path.root, 0, 0, path.sizes.getOr(0, 0), store);
        return;
    }
    let ty = p.model.types.getOr(id, "");
    if (ty != "Int" && ty != "Bool" && ty != "[Int;]" && ty != "[Bool;]") { report(p.model, id, "Unsupported heap element"); return; }
    if (store) { emit(p, id, "write", id); }
    emit(p, id, "read", path.root);
    emit(p, id, "read", path.selectors.getOr(0, 0));
    if (store) {
        emit(p, id, "read", id);
        if (ty == "Bool") {
            emit(p, id, "if");
            emit(p, id, "int", 1);
            emit(p, id, "else");
            emit(p, id, "int", 0);
            emit(p, id, "end");
        }
        if (heapArray(ty)) { emit(p, id, "ArrayReplace"); }
        else { emit(p, id, "ArrayStore"); }
    } else if (heapArray(ty)) { emit(p, id, "ArrayRow"); }
    else { emit(p, id, "ArrayLoad"); }
    if (ty == "Bool") {
        emit(p, id, "int", 0);
        emit(p, id, "NotEqual");
    }
}

@private func expression(p: Projection, key: Int, shared: Int = 0, slot: Int = 0) -> Void {
    let a = p.model;
    if (a.issues.size() != 0) { return; }
    let v = valueAt(p.module, key);
    let info = typeAt(p.module, v.ty);
    let ty = info.name;
    let id = v.source;
    let op = v.op;
    let args = v.operands;
    let first = args.getOr(0, 0);
    let second = args.getOr(1, 0);
    if (op == "NewExpr" || op == "NewRows") { allocateArray(p, v); return; }
    if (op == "freeArray") { expression(p, first); emit(p, id, "ArrayFree"); return; }
    if (op == "emptyArray") {
        for (let i = 0; i < info.extent; i++) {
            if (arrayElement(ty) == "Bool") { emit(p, id, "bool", 0); }
            else { emit(p, id, "int", 0); }
        }
        return;
    }
    if (op == "Count") {
        let arg = valueAt(p.module, first);
        let array = typeAt(p.module, arg.ty);
        if (array.kind == "array" && stringCount(array.name) == 0) {
            expression(p, first);
            if (heapArray(array.name)) {
                emit(p, id, "int", 0);
                emit(p, id, "ArrayLoad");
            } else {
                transfer(p, id, id, array.name, "discard");
                emit(p, id, "int", array.extent);
            }
            return;
        }
    }
    if (op == "valueBlock") {
        for (let i = 0; i < args.size() - 1; i++) { statement(p, args.getOr(i, 0), 0, p.actions.size()); }
        expression(p, args.getOr(args.size() - 1, 0));
        return;
    }
    if (op == "literal") {
        if (ty == "Int64") { emit(p, id, "int64", Int(v.literal), Int(v.literal / 4294967296)); }
        else if (ty == "Bool") { emit(p, id, "bool", Int(v.literal)); }
        else { emit(p, id, "int", Int(v.literal)); }
        return;
    }
    if (op == "string") {
        let text = p.module.strings.getOr(Int(v.literal), "");
        let index = p.ids.getOr(text, -1);
        if (index < 0) {
            index = p.literals.size();
            if (!p.literals.push(text)) { report(a, id, "Cannot allocate string literal"); return; }
            p.ids.put(text, index);
        }
        emit(p, id, "string", index);
        return;
    }
    if (op == "load" || op == "addressOf") {
        let loc = placeAt(p.module, v.place);
        if (op == "load" && loc.kind == "index" && ty == "String") {
            let base = placeAt(p.module, loc.base);
            let array = typeAt(p.module, base.ty);
            transfer(p, id, place(p, loc.base), array.name, "read");
            expression(p, loc.input);
            emit(p, id, "Index");
            return;
        }
        if (op == "load" && loc.kind == "index" && shared != v.place) {
            let path = arrayPlace(p, v.place);
            accessArray(p, loc.source, path, false);
            return;
        }
        let src = slot;
        if (shared != v.place) { src = place(p, v.place); }
        if (op == "addressOf") {
            if (!p.memory.contains(toString(src))) { report(a, id, "Expected addressable local"); return; }
            emit(p, id, "read", src);
        } else { transfer(p, id, src, ty, "read", 0, v.ty); }
        return;
    }
    if (op == "store" || op == "postStore") {
        let loc = placeAt(p.module, v.place);
        if (loc.kind == "index" && ty != "String") {
            let path = arrayPlace(p, v.place);
            if (op == "postStore" || textOf(a.tree, id, "op") != "=") {
                accessArray(p, loc.source, path, false);
                emit(p, id, "write", id);
            }
            expression(p, first, v.place, id);
            accessArray(p, loc.source, path, true);
            if (op == "postStore") { emit(p, id, "discard"); emit(p, id, "read", id); }
            return;
        }
        let dest = place(p, v.place);
        if (op == "postStore") { transfer(p, id, dest, ty, "read", 0, v.ty); }
        expression(p, first, v.place, dest);
        transfer(p, id, dest, ty, "write", 0, v.ty);
        if (op == "store") { transfer(p, id, dest, ty, "read", 0, v.ty); }
        return;
    }
    if (op == "convert") {
        let input = valueAt(p.module, first);
        let from = typeAt(p.module, input.ty);
        expression(p, first);
        if (from.name == "Int" && ty == "Int64") { emit(p, id, "Extend"); }
        else if (from.kind != "ptr" || info.kind != "constptr") { report(a, id, "Unsupported scalar conversion"); }
        return;
    }
    if (op == "select" || op == "&&" || op == "||") {
        expression(p, first);
        emit(p, id, "if");
        if (op == "||") { emit(p, id, "bool", 1); } else { expression(p, second); }
        emit(p, id, "else");
        if (op == "&&") { emit(p, id, "bool", 0); }
        else if (op == "||") { expression(p, second); }
        else { expression(p, args.getOr(2, 0)); }
        emit(p, id, "end");
        return;
    }
    if (op == "array" || op == "Slice" || op == "construct" || op == "call" || op == "indirect" || op == "closure") {
        let arity = 0;
        let start = 0;
        let target = v.decl;
        if (op == "indirect") {
            let callee = valueAt(p.module, first);
            let local = placeAt(p.module, callee.place);
            let direct = p.fields.getOr("lambda:" + toString(local.decl), 0);
            if (direct != 0 && callee.op == "load") {
                target = direct;
                start = 1;
                let captures = a.captures.getOr(target, makeSymbols());
                for (let i = 0; i < captures.size(); i++) {
                    let slot = captures.getOr(i, 0);
                    let typeId = p.module.symbols.getOr(slot, 0);
                    let capture = typeAt(p.module, typeId);
                    arity += transfer(p, id, fieldSlot(p, local.decl, slot), capture.name, "read", 0, typeId);
                }
            }
        }
        for (let i = start; i < args.size(); i++) {
            let arg = args.getOr(i, 0);
            expression(p, arg);
            if (op == "call" || op == "closure" || (op == "indirect" && i > 0)) {
                let item = valueAt(p.module, arg);
                let typeInfo = typeAt(p.module, item.ty);
                arity += transfer(p, item.source, item.source, typeInfo.name, "width", 0, item.ty);
            }
        }
        if (op == "construct") { return; }
        if (op == "Slice") { emit(p, id, op, args.size()); return; }
        if (op == "array") {
            if (stringCount(ty) == 0) { return; }
            if (stringCount(ty) != args.size()) { report(a, id, "Unsupported scalar array"); return; }
            emit(p, id, "Strings", args.size());
            return;
        }
        emit(p, id, "arity", arity);
        if (op == "call" || start == 1) { emit(p, id, "call" + resultKind(p, id, ty), target); }
        else { emit(p, id, op + ty, v.decl); }
        return;
    }
    if (ty == "Int64" && op == "unary-") { emit(p, id, "int64", 0); }
    expression(p, first, shared, slot);
    if (second != 0) { expression(p, second); }
    let code = operation(op);
    if (op == "unary+") { return; }
    if (op == "unary-") {
        code = "Negate";
        if (ty == "Int64") { code = "Subtract"; }
    }
    if (op == "unary!") { code = "Not"; }
    if (op == "unary~") { code = "Complement"; }
    if (ty == "String" && code == "Add") { code = "Concat"; }
    if (op == "Length" || op == "Count" || op == "Distance" || op == "Advance" ||
        op == "OffsetFirst" || op == "Retreat") { code = op; }
    if (code == "") { report(a, id, "Unsupported scalar operator " + op); return; }
    emit(p, id, code);
}

@private func discard(p: Projection, key: Int) -> Void {
    let v = valueAt(p.module, key);
    let ty = typeAt(p.module, v.ty);
    expression(p, key);
    transfer(p, v.source, v.source, ty.name, "discard", 0, v.ty);
}

@private func cleanups(p: Projection, base: Int) -> Void {
    for (let i = p.actions.size(); i > base; i--) { discard(p, p.actions.getOr(i - 1, 0)); }
}

@private func statement(p: Projection, key: Int, loop: Int, loopBase: Int) -> Void {
    let a = p.model;
    if (a.issues.size() != 0) { return; }
    let v = valueAt(p.module, key);
    let id = v.source;
    let kind = v.op;
    let args = v.operands;
    let first = args.getOr(0, 0);
    if (kind == "block") {
        let base = p.actions.size();
        for (let i = 0; i < args.size(); i++) { statement(p, args.getOr(i, 0), loop, loopBase); }
        if (p.actions.size() > base) {
            emit(p, id, "fallthrough");
            cleanups(p, base);
            emit(p, id, "finish");
            while (p.actions.size() > base) { p.actions.removeAt(p.actions.size() - 1); }
        }
    } else if (kind == "defer") {
        if (!p.actions.push(first)) { report(a, id, "Cannot register cleanup"); }
    } else if (kind == "return") {
        if (first != 0) { expression(p, first); }
        cleanups(p, 0);
        emit(p, id, "return");
    } else if (kind == "init") {
        let ty = typeAt(p.module, v.ty);
        // Expanded lambdas can capture records. Snapshot each capture at the
        // declaration, then pass those slots to the generated direct call.
        let init = valueAt(p.module, first);
        let origin = astNode(a.tree, init.decl);
        if (init.op == "closure" && origin.kind == "LambdaExpr" && origin.previous != 0) {
            let captures = a.captures.getOr(init.decl, makeSymbols());
            p.fields.put("lambda:" + toString(id), init.decl);
            for (let i = 0; i < captures.size(); i++) {
                let slot = captures.getOr(i, 0);
                let typeId = p.module.symbols.getOr(slot, 0);
                let capture = typeAt(p.module, typeId);
                expression(p, init.operands.getOr(i, 0));
                transfer(p, id, fieldSlot(p, id, slot), capture.name, "write", 0, typeId);
            }
            return;
        }
        if (p.memory.contains(toString(id))) {
            emit(p, id, "alloc*" + layout(p, id, ty.name, 0, v.ty));
            emit(p, id, "write", id);
        }
        expression(p, first);
        transfer(p, id, id, ty.name, "write", 0, v.ty);
    } else if (kind == "discard") { discard(p, first); }
    else if (kind == "IfStmt") {
        expression(p, first);
        emit(p, id, "if");
        statement(p, args.getOr(1, 0), loop, loopBase);
        emit(p, id, "else");
        if (args.size() > 2) { statement(p, args.getOr(2, 0), loop, loopBase); }
        emit(p, id, "end");
    } else if (kind == "WhileStmt" || kind == "ForStmt") {
        let start = 0;
        if (kind == "ForStmt") { statement(p, first, loop, loopBase); start = 1; }
        emit(p, id, "While", id);
        expression(p, args.getOr(start, 0));
        emit(p, id, "body");
        statement(p, args.getOr(start + 1, 0), id, p.actions.size());
        emit(p, id, "step");
        if (kind == "ForStmt") { discard(p, args.getOr(3, 0)); }
        emit(p, id, "back", id);
    } else if (kind == "BreakStmt" || kind == "ContinueStmt") {
        cleanups(p, loopBase);
        emit(p, id, kind, loop);
    } else { report(a, id, "Unsupported scalar statement " + kind); }
}

func sourceFunction(a: Analysis, index: Int) -> Int {
    if (index < a.functions.size()) { return a.functions.getOr(index, 0); }
    return a.captures.keyOr(index - a.functions.size(), 0);
}

func lowerSource(a: Analysis, files: SourceFiles, program: ScalarProgram) -> FlowCheck {
    let module = typedModule();
    if (!buildTyped(a, module)) {
        let issue = a.issues.getOr(0, Issue(0, "Invalid Typed IR"));
        return FlowCheck(false, -1, -1, issue.message, 0);
    }
    return lowerTyped(a, module, files, program);
}

func lowerTyped(a: Analysis, module: TypedModule, files: SourceFiles, program: ScalarProgram) -> FlowCheck {
    let streams = makeEventStreams();
    let ids = makeFieldSlots();
    let memory = makeFieldSlots();
    for (let i = 1; i <= module.values.size(); i++) {
        let v = valueAt(module, i);
        if (v.op != "addressOf") { continue; }
        let loc = placeAt(module, v.place);
        while (loc.kind == "field") { loc = placeAt(module, loc.base); }
        if (loc.kind == "local") { memory.put(toString(loc.decl), 1); }
    }
    for (let i = 0; i < module.functions.size() && a.issues.size() == 0; i++) {
        let item = module.functions.getOr(i, Function(0, "", 0, makeIRFields(), makeIRIds()));
        let fn = item.decl;
        let file = files.getOr(fileOf(a.tree, fn) - 1, SourceFile("", "", 0, makeLineStarts(), false));
        let ret = typeAt(module, item.result);
        let result = ret.name;
        let p = Projection(a, module, file, makeEvents(), makeSymbols(), makeFieldSlots(), memory, stringBuilder(), program.literals, ids);
        if (i >= a.functions.size() && pointerBase(result) != "") {
            report(a, fn, "Pointer results may escape local storage");
            break;
        }
        emit(p, fn, resultKind(p, fn, result), fn);
        let slots = a.captures.getOr(fn, makeSymbols());
        for (let j = 0; j < slots.size(); j++) {
            let slot = slots.getOr(j, 0);
            let capture = typeAt(module, module.symbols.getOr(slot, 0));
            let ty = capture.name;
            transfer(p, fn, slot, ty, "param", 0, module.symbols.getOr(slot, 0));
        }
        for (let j = 0; j < item.params.size(); j++) {
            let param = item.params.getOr(j, IRField(0, "", 0));
            let ty = typeAt(module, param.ty);
            transfer(p, param.decl, param.decl, ty.name, "param", 0, param.ty);
        }
        for (let j = 0; j < item.body.size(); j++) { statement(p, item.body.getOr(j, 0), 0, 0); }
        if (!streams.push(p.events)) { report(a, fn, "Cannot allocate scalar function"); }
    }
    if (a.issues.size() != 0) {
        let issue = a.issues.getOr(0, Issue(0, ""));
        return FlowCheck(false, -1, -1, issue.message, 0);
    }
    let checked = lowerEvents(streams, program);
    if (!checked.ok && checked.message == "Pointer results may escape local storage") {
        report(a, sourceFunction(a, checked.slot), checked.message);
    }
    return checked;
}
