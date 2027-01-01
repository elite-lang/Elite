import compiler.translater.declarations.Layout;
import compiler.typesystem.types.Types;
import compiler.translater.typed.Build;
import compiler.translater.declarations.Generics;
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

// A field inside a union is a view of the owner's words. The ordinary
// scalar calling convention still uses one stack value per record leaf.
struct PayloadView { let owner: Int; let offset: Int; let ty: Int; }
specialize PayloadViews = std.Map(Int, PayloadView);
specialize PayloadLayouts = std.Map(Int, Layout);
struct Payloads { let views: PayloadViews; let layouts: PayloadLayouts; let offsets: TypeIndex; }


// Source bindings and overload targets use B6 declaration IDs. Field slots are local to one function.
struct Projection {
    let model: Analysis;
    let module: TypedModule;
    let file: SourceFile;
    let events: Events;
    let actions: Symbols;
    let fields: FieldSlots;
    let memory: FieldSlots;
    let heap: FieldSlots;
    let layout: StringBuilder;
    let literals: SlotTypes;
    let ids: FieldSlots;
    let payloads: Payloads;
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

// Low word first. The first word aliases the parent slot. Additional
// words use negative field keys, disjoint from declaration IDs.
@private func wordSlot(p: Projection, parent: Int, index: Int) -> Int {
    if (index == 0) { return parent; }
    return fieldSlot(p, parent, -index);
}

@private func words(ty: String) -> Int {
    if (!startsWith(ty, "#")) { return 0; }
    return parseInt(ty[1:len(ty)]).value;
}

// Compute native byte offsets from the resolved field identities. In
// particular, a nested variant is a record containing a tag and a union.
// Padding belongs to the record, and all alternatives start at byte zero.
@private func payloadLayout(p: Projection, id: Int, key: Int, depth: Int = 0) -> Layout {
    let invalid = Layout(0, 0, -1);
    let layouts = p.payloads.layouts;
    if (layouts.contains(key)) { return layouts.getOr(key, invalid); }
    let info = typeAt(p.module, key);
    if (depth >= 64) { report(p.model, id, "Recursive or unsupported union payload"); return invalid; }
    let bytes = 0;
    let align = 1;
    if (info.kind == "record" || info.kind == "union") {
        for (let i = 0; i < info.fields.size(); i++) {
            let field = info.fields.getOr(i, IRField(0, "", 0));
            let child = payloadLayout(p, id, field.ty, depth + 1);
            if (child.alignment == 0) { return invalid; }
            let start = 0;
            if (info.kind == "record") {
                start = (bytes + child.alignment - 1) / child.alignment * child.alignment;
            }
            p.payloads.offsets.put(field.decl, start);
            if (align < child.alignment) { align = child.alignment; }
            if (bytes < start + child.bytes) { bytes = start + child.bytes; }
            if (bytes > 4096) { report(p.model, id, "Unsupported scalar union size"); return invalid; }
        }
        bytes = (bytes + align - 1) / align * align;
        if (info.kind == "union" && bytes != p.model.names.sizes.getOr(info.decl, -1)) {
            report(p.model, id, "Unsupported nested union layout: " + info.name);
            return invalid;
        }
    } else {
        let base = info.name;
        if (info.kind == "enum") {
            base = annotation(p.model.tree, info.decl, "underlying");
            if (base == "") { base = "Int"; }
        }
        bytes = numericWidth(base) / 8;
        if (base == "Bool") { bytes = 1; }
        if (bytes <= 0 || (bytes > 4 && base != "Float")) {
            report(p.model, id, "Unsupported union record field: " + info.name);
            return invalid;
        }
        align = bytes;
    }
    let result = Layout(bytes, align, -1);
    layouts.put(key, result);
    return result;
}

@private func payloadSlot(p: Projection, parent: Int, field: Int, key: Int) -> Int {
    let slot = fieldSlot(p, parent, field);
    let view = p.payloads.views.getOr(parent, PayloadView(parent, 0, 0));
    let offset = view.offset + p.payloads.offsets.getOr(field, 0);
    p.payloads.views.put(slot, PayloadView(view.owner, offset, key));
    return slot;
}

// Packed writes preserve neighboring bytes. A nested union itself travels
// as raw words, including a zero placeholder for an all-empty variant.
@private func transferPayload(p: Projection, id: Int, slot: Int, op: String) -> Int {
    let view = p.payloads.views.getOr(slot, PayloadView(0, 0, 0));
    let info = typeAt(p.module, view.ty);
    let shape = payloadLayout(p, id, view.ty);
    if (shape.alignment == 0) { return 0; }
    let index = view.offset / 4;
    if (shape.bytes == 0) {
        if (op == "write") { emit(p, id, "discard"); } else { emit(p, id, "int", 0); }
        return 1;
    }
    if (shape.bytes < 4 && info.kind != "union") {
        let base = info.name;
        if (info.kind == "enum") { base = annotation(p.model.tree, info.decl, "underlying"); }
        let target = wordSlot(p, view.owner, index);
        let shift = (view.offset % 4) * 8;
        if (op == "write") { writeNarrow(p, id, target, shift, base, false); }
        else { readNarrow(p, id, target, shift, base); }
        return 1;
    }
    let count = (shape.bytes + 3) / 4;
    for (let i = 0; i < count; i++) {
        let part = i;
        if (op == "write") { part = count - i - 1; }
        if (view.offset % 4 == 0 && (part + 1) * 4 <= shape.bytes) {
            emit(p, id, op, wordSlot(p, view.owner, index + part));
            continue;
        }
        // A byte-aligned union can cross a word boundary or share its
        // final word with another field. Copy only its own bytes.
        let scratch = fieldSlot(p, slot, 0);
        if (op == "write") { emit(p, id, "write", scratch); }
        for (let j = 0; j < 4 && part * 4 + j < shape.bytes; j++) {
            let pos = view.offset + part * 4 + j;
            let target = wordSlot(p, view.owner, pos / 4);
            let shift = (pos % 4) * 8;
            if (op == "write") {
                emit(p, id, "read", scratch);
                if (j != 0) { emit(p, id, "int", j * 8); emit(p, id, "ShiftRight"); }
                writeNarrow(p, id, target, shift, "UInt8", false);
            } else {
                readNarrow(p, id, target, shift, "UInt8");
                if (j != 0) {
                    emit(p, id, "int", j * 8);
                    emit(p, id, "ShiftLeft");
                    emit(p, id, "BitOr");
                }
            }
        }
    }
    return count;
}

@private func storage(p: Projection, id: Int, ty: String, known: Int = 0) -> String {
    let a = p.model;
    if (startsWith(ty, "Fn(")) {
        let parts = fnParts(ty);
        let lowered = makeTypeParts();
        for (let i = 0; i < parts.size(); i++) {
            let part = parts.getOr(i, "");
            if (i + 1 < parts.size() && pointerBase(part) != "") {
                part = "*" + layout(p, id, pointerBase(part));
            }
            lowered.push(part);
        }
        return appliedName(lowered, "Fn");
    }
    if (ty == "Int" || ty == "Bool" || startsWith(ty, "#")) { return ty; }
    if (ty == "Float") { return "#2"; }
    if (numericWidth(ty) > 0 && numericWidth(ty) <= 32) { return "Int"; }
    let t = a.tree;
    if (flowValueType(ty) || pointerBase(ty) != "" || stringCount(ty) > 0) { return ty; }
    let key = known;
    if (key == 0) { key = resolveType(p.module, a, id, ty); }
    let nominal = typeAt(p.module, key);
    let found = nominal.decl;
    if (kindOf(t, found) == "EnumDecl") {
        let base = annotation(t, found, "underlying");
        if (base == "Int64" || base == "UInt64") { return "#2"; }
        return "Int";
    }
    if (kindOf(t, found) == "UnionDecl") {
        let bytes = a.names.sizes.getOr(found, 0);
        let body = childOf(t, found, "body");
        let node = astNode(t, body);
        let empty = node.count > 0;
        for (let i = 0; i < node.count; i++) {
            let field = astAt(t, body, i).child;
            let member = a.types.getOr(field, "");
            let key = p.module.symbols.getOr(field, 0);
            let row = typeAt(p.module, key);
            if (row.kind == "record" || row.kind == "union") {
                let shape = payloadLayout(p, id, key);
                if (shape.alignment == 0) { return ""; }
                if (shape.bytes > bytes) { report(a, id, "Invalid union payload layout"); return ""; }
                if (shape.bytes > 0) { empty = false; }
                continue;
            }
            empty = false;
            let element = arrayElement(member);
            if (element != "") { member = element; }
            if (member == "Bool" || floating(member) ||
                (numericWidth(member) > 0 && numericWidth(member) <= 32)) { continue; }
            let nominal = typeAt(p.module, resolveType(p.module, a, field, member));
            if (kindOf(t, nominal.decl) != "EnumDecl") {
                report(a, id, "Unsupported scalar union field: " + member);
                return "";
            }
        }
        if (empty) { return "Int"; }
        if (bytes <= 0 || bytes > 4096) { report(a, id, "Unsupported scalar union size"); return ""; }
        if (bytes <= 4) { return "Int"; }
        return "#" + toString((bytes + 3) / 4);
    }
    return ty;
}

// Reinterpret the host literal bytes; numeric conversion would lose the
// representation shared by the floating and integer members of a union.
union SingleBits { real: Float32; raw: Int; }
union DoubleBits { real: Float; raw: Int64; }
@private func strtof(text: String, end: *Void) -> Float32;
@private func strtod(text: String, end: *Void) -> Float;

@private func emitWide(p: Projection, id: Int, value: Int64) -> Void {
    emit(p, id, "int", Int(value));
    emit(p, id, "int", Int(UInt64(value) >> UInt64(32)));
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
// An address-taken pointer local occupies one pointer cell, tagged P.
@private func layout(p: Projection, id: Int, ty: String, depth: Int = 0, known: Int = 0) -> String {
    if (ty == "Int") { return "I"; }
    if (ty == "Bool") { return "B"; }
    if (ty == "Float") { return "II"; }
    if (pointerBase(ty) != "" || heapArray(ty)) { return "P"; }
    if (depth < 64 && arrayElement(ty) != "" && !heapArray(ty)) {
        let item = layout(p, id, arrayElement(ty), depth + 1);
        let count = fixedLength(arrayShape(ty));
        if (count <= 0 || count > 1024 || count * len(item) > 1024) {
            report(p.model, id, "Unsupported addressable array size"); return "";
        }
        let shape = stringBuilder();
        for (let i = 0; i < count; i++) { shape.append(item); }
        return shape.toString();
    }
    if (depth >= 64) {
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
    let heap = p.heap.contains(toString(slot));
    if (shape == "P") {
        emit(p, id, "read", slot);
        if (op == "read") { emit(p, id, "Load" + resultKind(p, id, ty)); }
        else { emit(p, id, "Store"); }
        return 1;
    }
    let leaves = makeTypeParts();
    if (arrayElement(ty) != "" && !heapArray(ty)) {
        let element = arrayElement(ty);
        let part = layout(p, id, element, 1);
        let count = fixedLength(arrayShape(ty));
        for (let i = 0; i < count; i++) {
            for (let j = 0; j < len(part); j++) { leaves.push(element); }
        }
    } else if (pointerBase(ty) == "" && !heapArray(ty) && ty != "Int" && ty != "Bool" &&
               ty != "Float" && ty != "Int64" && ty != "String" && !startsWith(ty, "#")) {
        let info = recordInfo(p, id, ty);
        for (let i = 0; i < info.fields.size(); i++) {
            let field = info.fields.getOr(i, IRField(0, "", 0));
            let child = typeAt(p.module, field.ty);
            let part = layout(p, id, child.name, 1, field.ty);
            for (let j = 0; j < len(part); j++) { leaves.push(child.name); }
        }
    }
    for (let i = 0; i < len(shape); i++) {
        let index = i;
        if (op == "write") { index = len(shape) - 1 - i; }
        emit(p, id, "read", slot);
        if (len(shape) > 1) {
            if (heap) { emit(p, id, "heapField*" + shape[index:index + 1], index); }
            else { emit(p, id, "field*" + shape[index:index + 1], index); }
        }
        if (op == "read") {
            if (shape[index:index + 1] == "P") {
                let leaf = ty;
                if (index < leaves.size()) { leaf = leaves.getOr(index, ty); }
                emit(p, id, "Load" + resultKind(p, id, leaf));
            } else { emit(p, id, "Load"); }
        } else { emit(p, id, "Store"); }
    }
    return len(shape);
}

// Constructors leave all leaves on the stack in declaration order. Store
// in reverse order so that the entire RHS is evaluated before any mutation.
@private func transfer(p: Projection, id: Int, slot: Int, sourceType: String, op: String, depth: Int = 0, known: Int = 0) -> Int {
    let ty = storage(p, id, sourceType, known);
    let a = p.model;
    if (a.issues.size() != 0) { return 0; }
    if ((op == "read" || op == "write") && p.payloads.views.contains(slot)) {
        let view = p.payloads.views.getOr(slot, PayloadView(0, 0, 0));
        let item = typeAt(p.module, view.ty);
        if (item.kind != "record") { return transferPayload(p, id, slot, op); }
        if (item.fields.size() == 0) { return 0; }
    }
    if ((op == "read" || op == "write") && p.memory.contains(toString(slot))) {
        return memoryTransfer(p, id, slot, ty, op);
    }
    if (pointerBase(ty) != "") {
        if (op == "param") { emit(p, id, "param*" + layout(p, id, pointerBase(ty)), slot); }
        else if (op == "layout") { p.layout.append("P"); }
        else if (op == "tuple") {
            if (p.layout.size() > 0 && !p.layout.append(",")) { report(a, id, "Cannot allocate result layout"); }
            if (!p.layout.append("*" + layout(p, id, pointerBase(ty)))) { report(a, id, "Cannot allocate result layout"); }
        }
        else if (op != "width") { emit(p, id, op, slot); }
        return 1;
    }
    if (heapArray(ty)) {
        if (op == "param") { emit(p, id, "paramArray", slot); }
        else if (op == "layout") { p.layout.append("P"); }
        else if (op == "tuple") {
            if (p.layout.size() > 0 && !p.layout.append(",")) { report(a, id, "Cannot allocate result layout"); }
            if (!p.layout.append("Array")) { report(a, id, "Cannot allocate result layout"); }
        }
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
        if (depth > 0 && ty != "Int" && ty != "Bool" && ty != "String" && ty != "Int64" && ty != "Float") { report(a, id, "Unsupported function field"); return 0; }
        if (op == "param") { emit(p, id, "param" + ty, slot); }
        else if (op == "layout") {
            let tag = "I";
            if (ty == "Int64") { tag = "L"; }
            if (ty == "Bool") { tag = "B"; }
            if (ty == "String") { tag = "S"; }
            if (ty == "Float") { tag = "F"; }
            if (!p.layout.append(tag)) { report(a, id, "Cannot allocate result layout"); }
        }
        else if (op == "tuple") {
            if (p.layout.size() > 0 && !p.layout.append(",")) { report(a, id, "Cannot allocate result layout"); }
            if (!p.layout.append(ty)) { report(a, id, "Cannot allocate result layout"); }
        }
        else if (op != "width") { emit(p, id, op, slot); }
        return 1;
    }
    if (stringCount(ty) > 0 && (op == "read" || op == "write" || op == "discard")) {
        emit(p, id, op, slot);
        return 1;
    }
    let width = words(ty);
    if (width > 0) {
        for (let i = 0; i < width; i++) {
            let index = i;
            if (op == "write") { index = width - 1 - i; }
            transfer(p, id, wordSlot(p, slot, index), "Int", op);
        }
        return width;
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
        if (op != "width" && op != "discard" && op != "layout" && op != "tuple") {
            if (p.payloads.views.contains(slot)) { child = payloadSlot(p, slot, field, member.ty); }
            else { child = fieldSlot(p, slot, field); }
        }
        count += transfer(p, id, child, fieldType.name, op, depth + 1, member.ty);
        if (count > 1024) { report(a, id, "Record exceeds 1024 scalar fields"); }
    }
    return count;
}

@private func resultKind(p: Projection, id: Int, sourceType: String) -> String {
    if (sourceType == "Void") { return "Void"; }
    let ty = storage(p, id, sourceType);
    if (pointerBase(ty) != "") { return "*" + layout(p, id, pointerBase(ty)); }
    if (heapArray(ty)) { return "Array"; }
    if (flowValueType(ty)) { return ty; }
    p.layout.clear();
    transfer(p, id, 0, ty, "tuple");
    let leaves = toString(p.layout);
    let pointer = false;
    for (let i = 0; i < len(leaves); i++) {
        if (leaves[i:i + 1] == "*") { pointer = true; }
    }
    if (!pointer) {
        p.layout.clear();
        transfer(p, id, 0, ty, "layout");
        return "Tuple:" + toString(p.layout);
    }
    return "Tuple:" + leaves;
}

@private func heapPlace(p: Projection, key: Int) -> Bool {
    if (key == 0) { return false; }
    let loc = placeAt(p.module, key);
    if (loc.kind == "local" || loc.kind == "parameter") { return p.heap.contains(toString(loc.decl)); }
    if (loc.kind == "field") { return heapPlace(p, loc.base); }
    if (loc.kind == "deref") { return heapPointer(p, loc.input); }
    if (loc.kind == "temporary" || loc.kind == "index") { return heapPlace(p, loc.base); }
    return false;
}

@private func heapPointer(p: Projection, id: Int) -> Bool {
    if (id == 0) { return false; }
    if (p.heap.contains(toString(id))) { return true; }
    let v = valueAt(p.module, id);
    if (p.heap.contains(toString(v.source))) { return true; }
    if (v.op == "NewExpr" || v.op == "NewRows") { return true; }
    if (v.op == "convert") { return heapPointer(p, v.operands.getOr(0, 0)); }
    if (v.op == "load" || v.op == "addressOf") {
        let loc = placeAt(p.module, v.place);
        if (loc.kind == "field") { return true; }
        return heapPlace(p, v.place);
    }
    return false;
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
    if (loc.kind == "index" && ty.name != "String") {
        let index = valueAt(p.module, loc.input);
        let base = placeAt(p.module, loc.base);
        let array = typeAt(p.module, base.ty);
        if (heapArray(array.name) || p.memory.contains(toString(base.decl))) {
            let path = arrayPlace(p, key);
            arrayAddress(p, id, path, ty.name);
            emit(p, id, "write", id);
            p.memory.put(toString(id), 1);
            return id;
        }
        if (index.op != "literal" || index.literal < Int64(0) || index.literal >= Int64(array.extent)) {
            report(p.model, id, "Expected constant array index"); return 0;
        }
        return fieldSlot(p, place(p, loc.base), -1-Int(index.literal));
    }
    if (loc.kind == "deref" && ty.kind == "union") {
        let input = valueAt(p.module, loc.input);
        let root = placeAt(p.module, input.place);
        if (input.op != "load" || root.kind != "local" || kindOf(p.model.tree, childOf(p.model.tree, root.decl, "initializer")) != "NewExpr") {
            report(p.model, id, "Expected local union allocation");
            return 0;
        }
        return root.decl;
    }
    let slot = fieldSlot(p, key, -60000);
    if (loc.kind == "deref") {
        expression(p, loc.input);
        if (ty.kind == "record" && heapPointer(p, loc.input)) { p.heap.put(toString(slot), 1); }
    } else if (loc.kind == "field") {
        let parent = place(p, loc.base);
        let ownerInfo = typeAt(p.module, placeAt(p.module, loc.base).ty);
        if (p.payloads.views.contains(parent) ||
            (ownerInfo.kind == "union" && (ty.kind == "record" || ty.kind == "union"))) {
            return payloadSlot(p, parent, loc.decl, loc.ty);
        }
        if (ownerInfo.kind == "union") { return parent; }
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
        if (p.heap.contains(toString(parent))) {
            emit(p, id, "heapField*" + layout(p, id, ty.name, 0, loc.ty), offset);
            p.heap.put(toString(slot), 1);
        } else { emit(p, id, "field*" + layout(p, id, ty.name, 0, loc.ty), offset); }
    } else { report(p.model, id, "Unsupported array element update"); return 0; }
    emit(p, id, "write", slot);
    p.memory.put(toString(slot), 1);
    return slot;
}

// Two operands are already on the stack. Compare every word, including
// the high half of tags that have identical low bits.
@private func equality(p: Projection, id: Int, ty: String, op: String) -> Void {
    let count = words(ty);
    if (count == 0) { emit(p, id, op); return; }
    let left = fieldSlot(p, id, -1);
    let right = fieldSlot(p, id, -2);
    transfer(p, id, right, ty, "write");
    transfer(p, id, left, ty, "write");
    for (let i = 0; i < count; i++) {
        emit(p, id, "read", wordSlot(p, left, i));
        emit(p, id, "read", wordSlot(p, right, i));
        emit(p, id, "BitXor");
        if (i != 0) { emit(p, id, "BitOr"); }
    }
    emit(p, id, "int", 0);
    emit(p, id, op);
}

@private func elementBits(p: Projection, id: Int, element: String) -> Int {
    let a = p.model;
    let t = a.tree;
    let bits = numericWidth(element);
    let nominal = typeAt(p.module, resolveType(p.module, a, id, element));
    let decl = nominal.decl;
    if (kindOf(t, decl) == "EnumDecl") {
        let underlying = annotation(t, decl, "underlying");
        bits = numericWidth(underlying);
        if (underlying == "") { bits = 32; }
    }
    if (element == "Bool") { bits = 8; }
    return bits;
}

// An indexed union access operates on the original words. Evaluate the
// index and RHS before dispatch so side effects occur exactly once.
struct ArrayAccess {
    let id: Int;
    let parent: Int;
    let stride: Int;
    let shift: Int;
    let base: String;
    let perWord: Int;
    let writing: Bool;
    let floating: Bool;
}

@private func guardIndex(p: Projection, id: Int, limit: Int, op: String) -> Void {
    emit(p, id, "read", id);
    emit(p, id, "int", limit);
    emit(p, id, op);
    emit(p, id, "if");
    emit(p, id, "trap");
    emit(p, id, "else");
    emit(p, id, "end");
}

// A balanced split limits control-flow depth to log2(number of words).
// Each write leaves the assigned value on the expression stack.
@private func selectWord(p: Projection, access: ArrayAccess, lo: Int, hi: Int) -> Void {
    let id = access.id;
    if (hi - lo > 1) {
        let mid = (lo + hi) / 2;
        emit(p, id, "read", id);
        emit(p, id, "int", mid * access.perWord);
        emit(p, id, "Less");
        emit(p, id, "if");
        selectWord(p, access, lo, mid);
        emit(p, id, "else");
        selectWord(p, access, mid, hi);
        emit(p, id, "end");
        return;
    }
    let slot = wordSlot(p, access.parent, lo * access.stride);
    if (access.stride == 2) {
        let high = wordSlot(p, access.parent, lo * 2 + 1);
        if (access.writing) {
            emit(p, id, "write", high);
            emit(p, id, "write", slot);
        }
        emit(p, id, "read", slot);
        emit(p, id, "read", high);
        return;
    }
    if (access.base == "") {
        if (access.writing) { emit(p, id, "write", slot); }
        emit(p, id, "read", slot);
    } else if (access.writing) {
        writeNarrow(p, id, slot, access.shift, access.base);
    } else {
        readNarrow(p, id, slot, access.shift, access.base);
    }
}

@private func indexedAccess(p: Projection, loc: Place, rhs: Int) -> Void {
    let a = p.model;
    let id = loc.source;
    let object = placeAt(p.module, loc.base);
    let array = typeAt(p.module, object.ty);
    let owner = typeAt(p.module, placeAt(p.module, object.base).ty);
    let count = array.extent;
    let fieldInfo = typeAt(p.module, array.element);
    let element = fieldInfo.name;
    let bits = elementBits(p, id, element);
    if (object.kind != "field" || owner.kind != "union" || count <= 0 || bits == 0) {
        report(a, id, "Expected fixed scalar array in a union");
        return;
    }
    let parent = place(p, loc.base);
    if (a.issues.size() != 0) { return; }
    let index = loc.input;
    let input = valueAt(p.module, index);
    let perWord = 32 / bits;
    let stride = 1;
    if (bits == 64) { perWord = 1; stride = 2; }
    let base = narrowBase(p, id, element);
    let first = 0;
    let end = (count + perWord - 1) / perWord;
    let shift = 0;
    if (input.op == "literal") {
        let n = input.literal;
        if (n < Int64(0) || n >= Int64(count)) { report(a, id, "Array index out of bounds"); return; }
        first = Int(n) / perWord;
        end = first + 1;
        shift = (Int(n) % perWord) * bits;
    } else {
        expression(p, index);
        emit(p, id, "write", id);
        guardIndex(p, id, 0, "Less");
        guardIndex(p, id, count, "GreaterEqual");
        if (perWord > 1) {
            let offset = fieldSlot(p, id, 0);
            emit(p, id, "read", id);
            emit(p, id, "int", perWord - 1);
            emit(p, id, "BitAnd");
            emit(p, id, "int", bits);
            emit(p, id, "Multiply");
            emit(p, id, "write", offset);
            // Negative shifts name a slot, positive shifts are constants.
            shift = -offset;
        }
    }
    if (rhs != 0) { expression(p, rhs); }
    selectWord(p, ArrayAccess(id, parent, stride, shift, base, perWord, rhs != 0, element == "Float"), first, end);
}

// Only union projections need masking. Ordinary record fields already
// have independent slots, including Bool slots of SSA type i1.
@private func narrowField(p: Projection, loc: Place) -> String {
    let ownerInfo = typeAt(p.module, placeAt(p.module, loc.base).ty);
    if (loc.kind != "field" || ownerInfo.kind != "union") { return ""; }
    let fieldInfo = typeAt(p.module, loc.ty);
    return narrowBase(p, loc.source, fieldInfo.name);
}

@private func narrowBase(p: Projection, id: Int, ty: String) -> String {
    let a = p.model;
    if (ty == "Bool") { return ty; }
    let base = ty;
    let nominal = typeAt(p.module, resolveType(p.module, a, id, ty));
    let decl = nominal.decl;
    if (kindOf(a.tree, decl) == "EnumDecl") { base = annotation(a.tree, decl, "underlying"); }
    let width = numericWidth(base);
    if (width == 8 || width == 16) { return base; }
    return "";
}

@private func fieldMask(base: String) -> Int {
    if (numericWidth(base) == 16) { return 65535; }
    return 255;
}

@private func packNarrow(p: Projection, id: Int, base: String) -> Void {
    if (base == "Bool") {
        emit(p, id, "if");
        emit(p, id, "int", 1);
        emit(p, id, "else");
        emit(p, id, "int", 0);
        emit(p, id, "end");
    } else {
        emit(p, id, "int", fieldMask(base));
        emit(p, id, "BitAnd");
    }
}

@private func readNarrow(p: Projection, id: Int, slot: Int, shift: Int, base: String) -> Void {
    emit(p, id, "read", slot);
    if (shift < 0) { emit(p, id, "read", -shift); emit(p, id, "ShiftRight"); }
    if (shift > 0) { emit(p, id, "int", shift); emit(p, id, "ShiftRight"); }
    emit(p, id, "int", fieldMask(base));
    emit(p, id, "BitAnd");
    if (base == "Bool") {
        emit(p, id, "int", 0);
        emit(p, id, "NotEqual");
    } else if (!unsignedInteger(base)) {
        let sign = (fieldMask(base) + 1) / 2;
        emit(p, id, "int", sign);
        emit(p, id, "BitXor");
        emit(p, id, "int", sign);
        emit(p, id, "Subtract");
    }
}

@private func writeNarrow(p: Projection, id: Int, slot: Int, shift: Int, base: String, reload: Bool = true) -> Void {
    packNarrow(p, id, base);
    if (shift < 0) {
        emit(p, id, "read", -shift);
        emit(p, id, "ShiftLeft");
        emit(p, id, "read", slot);
        emit(p, id, "int", fieldMask(base));
        emit(p, id, "read", -shift);
        emit(p, id, "ShiftLeft");
        emit(p, id, "int", -1);
        emit(p, id, "BitXor");
    } else {
        emit(p, id, "int", shift);
        emit(p, id, "ShiftLeft");
        emit(p, id, "read", slot);
        emit(p, id, "int", (fieldMask(base) << shift) ^ -1);
    }
    emit(p, id, "BitAnd");
    emit(p, id, "BitOr");
    emit(p, id, "write", slot);
    if (reload) { readNarrow(p, id, slot, shift, base); }
}

@private func lowerMatch(p: Projection, v: Value, blocks: Bool, loop: Int, loopBase: Int) -> Void {
    let id = v.source;
    let args = v.operands;
    let subject = args.getOr(0, 0);
    let input = valueAt(p.module, subject);
    let fieldInfo = typeAt(p.module, input.ty);
    let ty = storage(p, id, fieldInfo.name, input.ty);
    expression(p, subject);
    transfer(p, id, id, ty, "write");
    let branches = 0;
    let i = 1;
    while (i < args.size()) {
        if (i + 1 < args.size()) {
            transfer(p, id, id, ty, "read");
            let pattern = args.getOr(i, 0);
            expression(p, pattern);
            let patternValue = valueAt(p.module, pattern);
            equality(p, patternValue.source, ty, "Equal");
            emit(p, id, "if");
            branches++;
            i++;
        }
        if (blocks) { statement(p, args.getOr(i, 0), loop, loopBase); }
        else { expression(p, args.getOr(i, 0)); }
        i++;
        if (i < args.size()) { emit(p, id, "else"); }
    }
    while (branches > 0) { emit(p, id, "end"); branches--; }
}

@private func constructUnion(p: Projection, v: Value, ty: String) -> Void {
    let a = p.model;
    let id = v.source;
    let fieldInfo = typeAt(p.module, p.module.symbols.getOr(v.decl, 0));
    let source = fieldInfo.name;
    let value = v.operands.getOr(0, 0);
    let node = valueAt(p.module, value);
    let element = arrayElement(source);
    let used = 0;
    if (fieldInfo.kind == "record" || fieldInfo.kind == "union") {
        // Evaluate the complete RHS before writing any field. Initialize all
        // storage words so padding and untouched alternatives read as zero.
        expression(p, value);
        let scratch = fieldSlot(p, id, 0);
        let width = words(ty);
        if (ty == "Int") { width = 1; }
        for (let i = 0; i < width; i++) {
            emit(p, id, "int", 0);
            emit(p, id, "write", wordSlot(p, scratch, i));
        }
        let key = p.module.symbols.getOr(v.decl, 0);
        transfer(p, id, payloadSlot(p, scratch, v.decl, key), source, "write", 0, key);
        transfer(p, id, scratch, ty, "read");
        return;
    } else if (element != "") {
        if (node.op != "array") { report(a, id, "Expected union array literal"); return; }
        let bits = elementBits(p, id, element);
        let narrow = narrowBase(p, id, element);
        let items = node.operands;
        // Pack in source order. A partially filled last word is zero extended.
        for (let i = 0; i < items.size(); i++) {
            expression(p, items.getOr(i, 0));
            if (narrow == "") { continue; }
            packNarrow(p, id, narrow);
            let shift = (i * bits) % 32;
            if (shift != 0) {
                emit(p, id, "int", shift);
                emit(p, id, "ShiftLeft");
                emit(p, id, "BitOr");
            }
        }
        used = (items.size() * bits + 31) / 32;
    } else {
        expression(p, value);
        let narrow = narrowBase(p, id, source);
        if (narrow != "") { packNarrow(p, id, narrow); }
        used = words(storage(p, id, source));
        if (used == 0) { used = 1; }
    }
    let width = words(ty);
    if (ty == "Int") { width = 1; }
    for (let i = used; i < width; i++) { emit(p, id, "int", 0); }
}

@private func heapWidth(p: Projection, id: Int, element: String) -> Int {
    if (element == "Int" || element == "Bool" || element == "Float") { return 1; }
    if (pointerBase(element) != "" || heapArray(element)) { return 1; }
    let width = len(layout(p, id, element));
    if (width <= 0) { return 1; }
    return width;
}

@private func allocateRecord(p: Projection, v: Value) -> Void {
    let id = v.source;
    let ty = p.model.types.getOr(id, "");
    let record = pointerBase(ty);
    if (record == "") { report(p.model, id, "Expected record allocation"); return; }
    for (let i = 0; i < v.operands.size(); i++) { expression(p, v.operands.getOr(i, 0)); }
    let temp = fieldSlot(p, id, -30000);
    transfer(p, id, temp, record, "write");
    let cells = heapWidth(p, id, record);
    emit(p, id, "int", cells);
    emit(p, id, "heapAlloc*" + layout(p, id, record));
    emit(p, id, "write", id);
    p.memory.put(toString(id), 1);
    p.heap.put(toString(id), 1);
    transfer(p, id, temp, record, "read");
    memoryTransfer(p, id, id, record, "write");
    emit(p, id, "read", id);
}

@private func allocateArray(p: Projection, v: Value) -> Void {
    let id = v.source;
    let ty = p.model.types.getOr(id, "");
    if (v.op == "NewExpr" && childOf(p.model.tree, id, "dimensions") == 0 && pointerBase(ty) != "") {
        allocateRecord(p, v); return;
    }
    let element = arrayElement(ty);
    if (v.op != "NewRows" && element != "Int" && element != "Bool" && element != "Float" &&
        pointerBase(element) == "" && !heapArray(element) && layout(p, id, element) == "") {
        report(p.model, id, "Heap lowering requires Int, Bool or Float elements"); return;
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
    let width = heapWidth(p, id, element);
    if (width > 1) {
        emit(p, id, "int", width);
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
        if (result.heap) {
            emit(p, id, "read", result.root);
            if (p.memory.contains(toString(result.root))) { emit(p, id, "LoadArray"); }
        }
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
                let width = heapWidth(p, id, arrayElement(ty));
                if (width > 1) {
                    emit(p, id, "int", width);
                    emit(p, id, "Multiply");
                }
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

// An element address and an ordinary subscript share the checked,
// row-major selector. Reuse it even if the RHS changes the original index.
@private func arrayAddress(p: Projection, id: Int, path: ArrayPlace, ty: String) -> Void {
    if (path.selectors.size() != 1) { report(p.model, id, "Unsupported nested array address"); return; }
    emit(p, id, "read", path.root);
    if (path.heap) {
        if (ty != "Int") { report(p.model, id, "Expected Int array address"); return; }
        emit(p, id, "read", path.selectors.getOr(0, 0));
        emit(p, id, "ArrayAddress");
    } else {
        emit(p, id, "field*" + layout(p, id, ty), 0);
        emit(p, id, "read", path.selectors.getOr(0, 0));
        emit(p, id, "Advance");
    }
}

@private func accessArray(p: Projection, id: Int, path: ArrayPlace, store: Bool) -> Void {
    if (!path.heap && p.memory.contains(toString(path.root))) {
        let element = p.model.types.getOr(id, "");
        let ptr = fieldSlot(p, id, -20000);
        arrayAddress(p, id, path, element);
        emit(p, id, "write", ptr);
        if (store) { memoryTransfer(p, id, ptr, element, "write"); }
        memoryTransfer(p, id, ptr, element, "read");
        return;
    }
    if (!path.heap) {
        fixedChoice(p, id, path, path.root, 0, 0, path.sizes.getOr(0, 0), store);
        return;
    }
    let ty = p.model.types.getOr(id, "");
    if (ty == "Float") {
        // The heap reserves eight bytes per entry. Split and join the same
        // two words used by fixed arrays and union payloads.
        let offset = fieldSlot(p, id, -20001);
        emit(p, id, "read", path.selectors.getOr(0, 0));
        emit(p, id, "int", 2);
        emit(p, id, "ArrayProduct");
        emit(p, id, "write", offset);
        if (store) { transfer(p, id, id, ty, "write"); }
        for (let i = 0; i < 2; i++) {
            emit(p, id, "read", path.root);
            emit(p, id, "read", offset);
            if (i != 0) { emit(p, id, "int", 1); emit(p, id, "Add"); }
            if (store) { emit(p, id, "read", wordSlot(p, id, i)); emit(p, id, "ArrayStore"); }
            else { emit(p, id, "ArrayLoad"); }
        }
        return;
    }
    if (ty == "Int" || ty == "Bool" || ty == "[Int;]" || ty == "[Bool;]") {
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
        return;
    }
    let shape = layout(p, id, ty);
    if (shape == "") { report(p.model, id, "Unsupported heap element"); return; }
    let leaves = makeTypeParts();
    if (pointerBase(ty) != "" || heapArray(ty)) { leaves.push(ty); }
    else {
        let info = recordInfo(p, id, ty);
        for (let i = 0; i < info.fields.size(); i++) {
            let field = info.fields.getOr(i, IRField(0, "", 0));
            let child = typeAt(p.module, field.ty);
            let part = layout(p, id, child.name, 1, field.ty);
            for (let j = 0; j < len(part); j++) { leaves.push(child.name); }
        }
    }
    if (store) {
        for (let i = len(shape) - 1; i >= 0; i--) {
            emit(p, id, "write", fieldSlot(p, id, -41000 - i));
        }
    }
    for (let i = 0; i < len(shape); i++) {
        emit(p, id, "read", path.root);
        emit(p, id, "read", path.selectors.getOr(0, 0));
        if (i != 0) { emit(p, id, "int", i); emit(p, id, "Add"); }
        let leaf = ty;
        if (i < leaves.size()) { leaf = leaves.getOr(i, ty); }
        if (store) {
            emit(p, id, "read", fieldSlot(p, id, -41000 - i));
            if (shape[i:i + 1] == "P") { emit(p, id, "ArrayStorePtr"); }
            else { emit(p, id, "ArrayStore"); }
        } else if (shape[i:i + 1] == "P") { emit(p, id, "ArrayLoadPtr*" + resultKind(p, id, leaf)); }
        else { emit(p, id, "ArrayLoad"); }
    }
}

// The descriptor has two SSA slots keyed by the slice node: an absolute
// offset and a length. Views never own the backing array.
@private func checkViewOrder(p: Projection, id: Int, lower: Int, upper: Int) -> Void {
    emit(p, id, "read", lower);
    emit(p, id, "read", upper);
    emit(p, id, "Greater");
    emit(p, id, "if");
    emit(p, id, "trap");
    emit(p, id, "else");
    emit(p, id, "end");
}

@private func createView(p: Projection, v: Value) -> Void {
    let id = v.source;
    let start = fieldSlot(p, id, 0);
    let length = fieldSlot(p, id, 1);
    let end = fieldSlot(p, id, 2);
    let extent = fieldSlot(p, id, 3);
    if (v.decl != 0) {
        emit(p, id, "read", fieldSlot(p, v.decl, 1));
    } else {
        let parent = placeAt(p.module, v.place);
        let array = typeAt(p.module, parent.ty);
        if (heapArray(array.name)) {
            emit(p, id, "read", parent.decl);
            emit(p, id, "int", 0);
            emit(p, id, "ArrayLoad");
        } else { emit(p, id, "int", array.extent); }
    }
    emit(p, id, "write", extent);
    expression(p, v.operands.getOr(0, 0));
    emit(p, id, "write", id);
    if (v.operands.size() == 1) { emit(p, id, "read", extent); }
    else { expression(p, v.operands.getOr(1, 0)); }
    emit(p, id, "write", end);
    // Check 0 <= lower <= upper <= extent before computing the offset.
    // Both ends may equal extent, including for an empty array.
    guardIndex(p, id, 0, "Less");
    checkViewOrder(p, id, id, end);
    checkViewOrder(p, id, end, extent);
    emit(p, id, "read", id);
    if (v.decl != 0) {
        emit(p, id, "read", fieldSlot(p, v.decl, 0));
        emit(p, id, "Add");
    }
    emit(p, id, "write", start);
    emit(p, id, "read", end);
    emit(p, id, "read", id);
    emit(p, id, "Subtract");
    emit(p, id, "write", length);
}

// A runtime index cannot name a stable field slot. Copy the selected element
// into a temporary record, project the field, then write the record back.
@private func dynamicIndex(p: Projection, key: Int) -> Int {
    if (key == 0) { return 0; }
    let loc = placeAt(p.module, key);
    if (loc.kind == "field") { return dynamicIndex(p, loc.base); }
    if (loc.kind != "index") { return 0; }
    let ty = typeAt(p.module, loc.ty);
    if (ty.name == "String") { return 0; }
    let index = valueAt(p.module, loc.input);
    let array = typeAt(p.module, placeAt(p.module, loc.base).ty);
    if (index.op == "literal" && index.literal >= Int64(0) && index.literal < Int64(array.extent)) { return 0; }
    return key;
}

@private func projectedSlot(p: Projection, key: Int, root: Int, stop: Int) -> Int {
    if (key == stop) { return root; }
    let loc = placeAt(p.module, key);
    if (loc.kind != "field") { return 0; }
    let parent = projectedSlot(p, loc.base, root, stop);
    if (parent == 0) { return 0; }
    return fieldSlot(p, parent, loc.decl);
}

@private func materializeElement(p: Projection, indexPlace: Int, path: ArrayPlace) -> Int {
    let loc = placeAt(p.module, indexPlace);
    let array = typeAt(p.module, placeAt(p.module, loc.base).ty);
    let element = typeAt(p.module, array.element);
    let temp = fieldSlot(p, loc.source, -20000);
    accessArray(p, loc.source, path, false);
    transfer(p, loc.source, temp, element.name, "write", 0, array.element);
    return temp;
}

@private func storeElement(p: Projection, indexPlace: Int, path: ArrayPlace, temp: Int) -> Void {
    let loc = placeAt(p.module, indexPlace);
    let array = typeAt(p.module, placeAt(p.module, loc.base).ty);
    let element = typeAt(p.module, array.element);
    transfer(p, loc.source, temp, element.name, "read", 0, array.element);
    accessArray(p, loc.source, path, true);
    transfer(p, loc.source, temp, element.name, "discard", 0, array.element);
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
    if (op == "freeRecord") { expression(p, first); emit(p, id, "RecordFree"); return; }
    if (op == "emptyArray") {
        for (let i = 0; i < info.extent; i++) {
            if (arrayElement(ty) == "Bool") { emit(p, id, "bool", 0); }
            else { emit(p, id, "int", 0); }
        }
        return;
    }
    if (op == "viewLength" || op == "viewIndex") {
        let setup = first;
        if (op == "viewIndex") { setup = second; }
        if (setup != 0) { statement(p, setup, 0, 0); }
        if (op == "viewIndex") { expression(p, first); }
        emit(p, id, "read", fieldSlot(p, v.decl, 1));
        if (op == "viewIndex") {
            emit(p, id, "ArrayCheck");
            emit(p, id, "read", fieldSlot(p, v.decl, 0));
            emit(p, id, "Add");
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
    if (op == "unionValue") { constructUnion(p, v, storage(p, id, ty, v.ty)); return; }
    if (op == "match") { lowerMatch(p, v, false, 0, 0); return; }
    if (op == "tagInt") {
        let input = valueAt(p.module, first);
        expression(p, first);
        let fieldInfo = typeAt(p.module, input.ty);
        if (words(storage(p, id, fieldInfo.name, input.ty)) == 2) { emit(p, id, "discard"); }
        return;
    }
    if (op == "float") {
        let text = p.module.strings.getOr(Int(v.literal), "");
        if (ty == "Float32") {
            let bits = SingleBits(real: strtof(text, null));
            emit(p, id, "int", bits.raw);
            return;
        }
        let bits = DoubleBits(real: strtod(text, null));
        emitWide(p, id, bits.raw);
        return;
    }
    if (op == "literal" && info.kind == "enum" && words(storage(p, id, ty, v.ty)) == 2) {
        emitWide(p, id, v.literal);
        return;
    }
    if (op == "valueBlock") {
        for (let i = 0; i < args.size() - 1; i++) { statement(p, args.getOr(i, 0), 0, p.actions.size()); }
        expression(p, args.getOr(args.size() - 1, 0));
        return;
    }
    if (op == "literal") {
        if (ty == "Float") {
            let bits = DoubleBits(real: Float(v.literal));
            emitWide(p, id, bits.raw);
        } else if (ty == "Int64") { emit(p, id, "int64", Int(v.literal), Int(v.literal / 4294967296)); }
        else if (ty == "Bool") { emit(p, id, "bool", Int(v.literal)); }
        else { emit(p, id, "int", Int(v.literal)); }
        return;
    }
    if (op == "null") {
        emit(p, id, "null" + resultKind(p, id, ty));
        return;
    }
    if (op == "string" || op == "double") {
        let text = p.module.strings.getOr(Int(v.literal), "");
        let index = p.ids.getOr(text, -1);
        if (index < 0) {
            index = p.literals.size();
            if (!p.literals.push(text)) { report(a, id, "Cannot allocate string literal"); return; }
            p.ids.put(text, index);
        }
        emit(p, id, op, index);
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
        if (op == "load" && loc.kind == "index") {
            let object = placeAt(p.module, loc.base);
            let owner = typeAt(p.module, placeAt(p.module, object.base).ty);
            if (object.kind == "field" && owner.kind == "union") {
                indexedAccess(p, loc, 0);
                return;
            }
        }
        if (op == "load" && loc.kind == "index" && shared != v.place) {
            let path = arrayPlace(p, v.place);
            accessArray(p, loc.source, path, false);
            return;
        }
        let indexed = 0;
        if (shared != v.place) { indexed = dynamicIndex(p, v.place); }
        if (op == "load" && indexed != 0) {
            let path = arrayPlace(p, indexed);
            let temp = materializeElement(p, indexed, path);
            let src = projectedSlot(p, v.place, temp, indexed);
            if (src == 0) { report(a, id, "Expected constant array index"); return; }
            transfer(p, id, src, ty, "read", 0, v.ty);
            return;
        }
        let src = slot;
        if (shared != v.place) { src = place(p, v.place); }
        let narrow = narrowField(p, loc);
        if (op == "load" && narrow != "" && !p.payloads.views.contains(src)) { readNarrow(p, id, src, 0, narrow); return; }
        if (op == "addressOf") {
            if (!p.memory.contains(toString(src))) { report(a, id, "Expected addressable local"); return; }
            emit(p, id, "read", src);
        } else { transfer(p, id, src, ty, "read", 0, v.ty); }
        return;
    }
    if (op == "store" || op == "postStore") {
        let loc = placeAt(p.module, v.place);
        if (loc.kind == "index" && placeAt(p.module, loc.base).kind == "field") {
            let object = placeAt(p.module, loc.base);
            let owner = typeAt(p.module, placeAt(p.module, object.base).ty);
            if (owner.kind == "union") {
                if (ty == "String") { report(a, id, "Unsupported array element update"); return; }
                indexedAccess(p, loc, first);
                return;
            }
        }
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
        let indexed = dynamicIndex(p, v.place);
        if (indexed != 0) {
            let path = arrayPlace(p, indexed);
            let temp = materializeElement(p, indexed, path);
            let dest = projectedSlot(p, v.place, temp, indexed);
            if (dest == 0) { report(a, id, "Expected constant array index"); return; }
            if (op == "postStore") { transfer(p, id, dest, ty, "read", 0, v.ty); }
            expression(p, first, v.place, dest);
            transfer(p, id, dest, ty, "write", 0, v.ty);
            storeElement(p, indexed, path, temp);
            if (op == "store") { transfer(p, id, dest, ty, "read", 0, v.ty); }
            return;
        }
        let dest = place(p, v.place);
        let narrow = narrowField(p, loc);
        if (narrow != "" && !p.payloads.views.contains(dest)) {
            expression(p, first, v.place, dest);
            writeNarrow(p, id, dest, 0, narrow);
            return;
        }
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
        if (numericWidth(from.name) > 0 && numericWidth(from.name) <= 32 && numericWidth(ty) > 0 &&
            numericWidth(ty) <= 32 && !floating(from.name) && !floating(ty)) { return; }
        if (from.name == "Float" && ty == "Int") { emit(p, id, "FloatJoin"); emit(p, id, "FloatToInt"); }
        else if (from.name == "Int64" && ty == "Int") { emit(p, id, "Truncate"); }
        else if (from.name == "Int" && ty == "Int64") { emit(p, id, "Extend"); }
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
        if ((op == "call" || op == "construct") && namedOperands(p, id)) {
            // A receiver is positional and must precede all named arguments.
            let callee = childOf(a.tree, id, "callee");
            if (op == "call" && target != 0 && a.bindings.getOr(childOf(a.tree, callee, "member"), 0) == target) {
                let receiver = valueAt(p.module, first);
                let info = typeAt(p.module, receiver.ty);
                expression(p, first);
                arity += transfer(p, receiver.source, receiver.source, info.name, "width", 0, receiver.ty);
                start = 1;
            }
            let widths = op == "call";
            arity += lowerNamedOperands(p, id, args, start, widths);
        } else {
            for (let i = start; i < args.size(); i++) {
                let arg = args.getOr(i, 0);
                expression(p, arg);
                if (op == "call" || op == "closure" || (op == "indirect" && i > 0)) {
                    let item = valueAt(p.module, arg);
                    let typeInfo = typeAt(p.module, item.ty);
                    if (item.op == "double") { arity++; continue; }
                    arity += transfer(p, item.source, item.source, typeInfo.name, "width", 0, item.ty);
                }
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
        else if (op == "closure") { emit(p, id, op + storage(p, id, ty), v.decl); }
        else { emit(p, id, op + ty, v.decl); }
        return;
    }
    let left = valueAt(p.module, first);
    let lhs = typeAt(p.module, left.ty);
    if (floating(lhs.name)) {
        expression(p, first, shared, slot);
        if (op == "unary-") { emit(p, id, "int", 1 << 31); emit(p, id, "BitXor"); return; }
        if (op == "unary+") { return; }
        if (lhs.name != "Float" || second == 0 || operation(op) == "") {
            report(a, id, "Unsupported scalar floating operation"); return;
        }
        emit(p, id, "FloatJoin");
        expression(p, second);
        emit(p, id, "FloatJoin");
        emit(p, id, "Float" + operation(op));
        if (ty == "Float") { emit(p, id, "FloatSplit"); }
        return;
    }
    if ((op == "==" || op == "!=") && lhs.kind == "enum") {
        expression(p, first);
        expression(p, second);
        equality(p, id, storage(p, id, lhs.name, left.ty), operation(op));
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
    if (op == "ByteAt" || op == "Length" || op == "Count" || op == "Distance" || op == "PointerDiff" || op == "Advance" ||
        op == "OffsetFirst" || op == "Retreat") { code = op; }
    if (code == "") { report(a, id, "Unsupported scalar operator " + op); return; }
    emit(p, id, code);
}

@private func namedOperands(p: Projection, id: Int) -> Bool {
    let t = p.model.tree;
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field == "arguments" && kindOf(t, item.child) == "NamedArg") { return true; }
    }
    return false;
}

@private func operandSite(t: AstTree, arg: Int) -> Int {
    if (kindOf(t, arg) == "NamedArg") { return childOf(t, arg, "value"); }
    return arg;
}

@private func findOperand(p: Projection, args: IRIds, start: Int, site: Int) -> Int {
    for (let i = start; i < args.size(); i++) {
        let arg = args.getOr(i, 0);
        let item = valueAt(p.module, arg);
        if (item.source == site) { return arg; }
    }
    return 0;
}

@private func providedOperand(p: Projection, id: Int, site: Int) -> Bool {
    let t = p.model.tree;
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field == "arguments" && operandSite(t, item.child) == site) { return true; }
    }
    return false;
}

// Named arguments evaluate in source order, then reload in declaration order.
@private func lowerNamedOperands(p: Projection, id: Int, args: IRIds, start: Int, widths: Bool) -> Int {
    let a = p.model;
    let t = a.tree;
    let node = astNode(t, id);
    let index = 0;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field != "arguments") { continue; }
        let operand = findOperand(p, args, start, operandSite(t, item.child));
        if (operand == 0) { report(a, id, "Missing named operand"); return 0; }
        expression(p, operand);
        let written = valueAt(p.module, operand);
        let info = typeAt(p.module, written.ty);
        transfer(p, id, fieldSlot(p, id, index + 1), info.name, "write", 0, written.ty);
        index++;
    }
    for (let i = start; i < args.size(); i++) {
        let operand = args.getOr(i, 0);
        let current = valueAt(p.module, operand);
        if (providedOperand(p, id, current.source)) { continue; }
        expression(p, operand);
        let info = typeAt(p.module, current.ty);
        transfer(p, id, fieldSlot(p, id, args.size() + i + 1), info.name, "write", 0, current.ty);
    }
    let arity = 0;
    for (let i = start; i < args.size(); i++) {
        let operand = args.getOr(i, 0);
        let current = valueAt(p.module, operand);
        let site = current.source;
        let slot = 0;
        let seen = 0;
        for (let j = 0; j < node.count; j++) {
            let item = astAt(t, id, j);
            if (item.field != "arguments") { continue; }
            if (operandSite(t, item.child) == site) { slot = fieldSlot(p, id, seen + 1); }
            seen++;
        }
        if (slot == 0) { slot = fieldSlot(p, id, args.size() + i + 1); }
        let info = typeAt(p.module, current.ty);
        transfer(p, id, slot, info.name, "read", 0, current.ty);
        if (widths) {
            if (current.op == "double") { arity++; }
            else { arity += transfer(p, site, site, info.name, "width", 0, current.ty); }
        }
    }
    return arity;
}

@private func discard(p: Projection, key: Int) -> Void {
    let v = valueAt(p.module, key);
    let ty = typeAt(p.module, v.ty);
    expression(p, key);
    if (ty.name == "Void") { return; }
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
    if (kind == "view") { createView(p, v); return; }
    if (kind == "match") { lowerMatch(p, v, true, loop, loopBase); return; }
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
        if (first == 0) {
            let shape = storage(p, id, ty.name, v.ty);
            if (shape == "Bool") { emit(p, id, "bool", 0); }
            else if (shape == "Int64") { emit(p, id, "int64", 0); }
            else if (shape == "Float" || shape == "#2") {
                emit(p, id, "int", 0);
                emit(p, id, "int", 0);
            }
            else if (shape == "Int" || words(shape) > 0) {
                emit(p, id, "int", 0);
                for (let i = 1; i < words(shape); i++) { emit(p, id, "int", 0); }
            } else { report(a, id, "Unsupported uninitialized aggregate"); return; }
        } else { expression(p, first); }
        let initializer = valueAt(p.module, first);
        if (ty.kind == "ptr" && heapPointer(p, first)) { p.heap.put(toString(id), 1); }
        if (ty.kind == "ptr" && initializer.op == "unionValue") {
            let fieldInfo = typeAt(p.module, ty.element);
            transfer(p, id, id, fieldInfo.name, "write", 0, ty.element);
        } else { transfer(p, id, id, ty.name, "write", 0, v.ty); }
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
    } else if (kind == "DoWhileStmt" || kind == "DoUntilStmt") {
        let loopOp = "DoWhile";
        if (kind == "DoUntilStmt") { loopOp = "DoUntil"; }
        emit(p, id, loopOp, id);
        emit(p, id, "body");
        statement(p, first, id, p.actions.size());
        emit(p, id, "step");
        expression(p, args.getOr(1, 0));
        emit(p, id, "back", id);
    } else if (kind == "BreakStmt" || kind == "ContinueStmt") {
        cleanups(p, loopBase);
        emit(p, id, kind, loop);
    } else if (kind == "freeRecord") {
        expression(p, first);
        emit(p, id, "RecordFree");
        emit(p, id, "discard");
    } else if (kind == "store" || kind == "postStore") {
        expression(p, key);
        let ty = typeAt(p.module, v.ty);
        if (ty.name != "Void") { transfer(p, id, id, ty.name, "discard", 0, v.ty); }
    } else { report(a, id, "Unsupported scalar statement " + kind); }
}

func sourceFunction(a: Analysis, index: Int) -> Int {
    let slot = index;
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (a.names.metadata.contains(fn)) { continue; }
        if (genericFunction(a, fn) && !specialized(a, fn)) { continue; }
        if (slot == 0) { return fn; }
        slot--;
    }
    return a.captures.keyOr(slot, 0);
}

func lowerSource(a: Analysis, files: SourceFiles, program: ScalarProgram) -> FlowCheck {
    specializeInstances(a);
    if (a.issues.size() > 0) {
        let issue = a.issues.getOr(0, Issue(0, "Invalid specialization"));
        return FlowCheck(false, -1, -1, issue.message, 0);
    }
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
        while (loc.kind == "field" || loc.kind == "index") { loc = placeAt(module, loc.base); }
        let root = typeAt(module, loc.ty);
        if (loc.kind == "local" && !heapArray(root.name)) { memory.put(toString(loc.decl), 1); }
    }
    for (let i = 0; i < module.functions.size() && a.issues.size() == 0; i++) {
        let item = module.functions.getOr(i, Function(0, "", 0, makeIRFields(), makeIRIds()));
        let fn = item.decl;
        let file = files.getOr(fileOf(a.tree, fn) - 1, SourceFile("", "", 0, makeLineStarts(), false));
        let ret = typeAt(module, item.result);
        let result = ret.name;
        let p = Projection(a, module, file, makeEvents(), makeSymbols(), makeFieldSlots(), memory.clone(), makeFieldSlots(), stringBuilder(), program.literals, ids,
                           Payloads(makePayloadViews(), makePayloadLayouts(), makeTypeIndex()));
        if (kindOf(a.tree, fn) == "LambdaExpr" && pointerBase(result) != "") {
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
        let external = "";
        if (childOf(a.tree, fn, "body") == 0) {
            external = item.name;
            if (hasModifier(a.tree, fn, "$variadic")) { emit(p, fn, "param...", 0); }
        }
        program.externals.push(external);
        for (let j = 0; j < item.body.size(); j++) { statement(p, item.body.getOr(j, 0), 0, 0); }
        if (result == "Void" && p.actions.size() > 0) {
            emit(p, fn, "fallthrough");
            cleanups(p, 0);
            emit(p, fn, "finish");
        }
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
