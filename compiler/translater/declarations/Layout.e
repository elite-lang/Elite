import compiler.translater.declarations.TargetLayout;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.typesystem.types.Types;
import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;
import std.strings;

struct Layout { let bytes: Int; let alignment: Int; let offset: Int; }

func arrayLength(ty: String) -> Int {
    let element = arrayElement(ty);
    if (element == "") { return -1; }
    let count = parseInt(ty[len(element) + 2:len(ty) - 1]);
    if (!count.ok) { return -1; }
    return count.value;
}

@private func aligned(n: Int64, alignment: Int) -> Int64 {
    let unit = Int64(alignment);
    return (n + unit - Int64(1)) / unit * unit;
}

func nativeLayout(s: Scope, ty: String, index: Int = 0, depth: Int = 0) -> Layout {
    let invalid = Layout(0, 0, -1);
    if (depth > 64) { return invalid; }
    let width = numericWidth(ty) / 8;
    if (ty == "Bool") { width = 1; }
    if (ty == "String") { return Layout(16, targetAlignment(8), -1); }
    if (pointerBase(ty) != "") { width = targetPointerBytes(); }
    if (width > 0) { return Layout(width, targetAlignment(width), -1); }
    let element = arrayElement(ty);
    if (element != "") {
        let part = nativeLayout(s, element, -1, depth + 1);
        let total = Int64(arrayLength(ty)) * Int64(part.bytes);
        if (total < Int64(0) || total > Int64(2147483647)) { return invalid; }
        return Layout(Int(total), part.alignment, -1);
    }
    let t = s.analysis.tree;
    let decl = recordFor(s, ty);
    let kind = kindOf(t, decl);
    if (kind == "EnumDecl") {
        let base = annotation(t, decl, "underlying");
        if (base == "") { base = "Int"; }
        return nativeLayout(s, base, -1, depth + 1);
    }
    if (kind != "StructDecl" && kind != "UnionDecl" && kind != "RecordSpecialization") { return invalid; }
    let layout = recordLayout(s.analysis, decl);
    let body = layout.body;
    let node = astNode(t, body);
    let bytes = Int64(0);
    let alignment = 1;
    let offset = -1;
    for (let i = 0; i < node.count; i++) {
        let field = astAt(t, body, i).child;
        let part = nativeLayout(s, recordField(t, layout, field), -1, depth + 1);
        if (part.alignment == 0) { return invalid; }
        if (part.alignment > alignment) { alignment = part.alignment; }
        let start = Int64(0);
        if (kind != "UnionDecl") { start = aligned(bytes, part.alignment); }
        if (i == index) { offset = Int(start); }
        let end = start + Int64(part.bytes);
        if (end > bytes) { bytes = end; }
        if (bytes > Int64(2147483647)) { return invalid; }
    }
    bytes = aligned(bytes, alignment);
    if (bytes > Int64(2147483647)) { return invalid; }
    return Layout(Int(bytes), alignment, offset);
}
