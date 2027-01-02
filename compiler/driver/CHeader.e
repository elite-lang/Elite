import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.parser.sglr;
import compiler.parser.implode;
import compiler.source;
import compiler.translater.Project;
import compiler.translater.declarations.Scope;
import compiler.typesystem.inference.Shapes;
import compiler.typesystem.types.Types;
import std.fs;
import std.io;
import std.strings;

// Keep the exported identifier rules in sync with src/CodeGen/CHeader.cpp.
@private func cIdentifier(name: String) -> Bool {
    if (name == "") { return false; }
    let bytes = view(name);
    for (let i = 0; i < bytes.size(); i++) {
        let ch = bytes.byteAt(i);
        if ((ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122)) { continue; }
        if (i == 0 || (ch != 95 && (ch < 48 || ch > 57))) { return false; }
    }
    let reserved = " alignas alignof and and_eq asm auto bitand bitor bool break case catch char char8_t char16_t char32_t class " +
        "compl concept const consteval constexpr constinit const_cast continue co_await co_return co_yield decltype default delete " +
        "do double dynamic_cast else enum explicit export extern false float for friend goto if inline int long mutable namespace " +
        "new noexcept not not_eq nullptr operator or or_eq private protected public register reinterpret_cast requires restrict " +
        "return short signed sizeof static static_assert static_cast struct switch template this thread_local throw true try typedef " +
        "typeid typename union unsigned using virtual void volatile wchar_t while xor xor_eq int8_t int16_t int32_t int64_t " +
        "uint8_t uint16_t uint32_t uint64_t intptr_t uintptr_t intmax_t uintmax_t ";
    return view(reserved).find(" " + name + " ") < 0;
}

@private func encodeName(name: String) -> String {
    let digits = "0123456789abcdef";
    let bytes = view(name);
    let out = "";
    for (let i = 0; i < bytes.size(); i++) {
        let hi = bytes.byteAt(i) / 16;
        let lo = bytes.byteAt(i) % 16;
        out = out + digits[hi:hi + 1] + digits[lo:lo + 1];
    }
    return out;
}

// src/Translater/Overload.h encodes scalar overloads by parameter type.
@private func encodeType(ty: String) -> String {
    let base = pointerBase(ty);
    if (base != "") {
        let code = encodeType(base);
        if (code == "") { return ""; }
        if (startsWith(ty, "*const ")) { return "q" + code; }
        return "p" + code;
    }
    if (ty == "Void") { return "k0"; }
    if (ty == "Bool") { return "k1"; }
    if (ty == "String") { return "k4"; }
    if (numericWidth(ty) == 0) { return ""; }
    let width = toString(numericWidth(ty));
    if (floating(ty)) { return "f" + width; }
    if (unsignedInteger(ty)) { return "u" + width; }
    return "i" + width;
}

struct HeaderTypes {
    let analysis: Analysis;
    let tags: TypeParts;
    let declared: Assigned;
    let defined: Assigned;
    let definitions: TypeParts;
}

@private func spelling(h: HeaderTypes, ty: String, indirect: Bool = false) -> String {
    if (ty == "Void") { return "void"; }
    if (ty == "Bool") { return "bool"; }
    if (ty == "String") { return "const char *"; }
    if (ty == "Float") { return "double"; }
    if (ty == "Float32") { return "float"; }
    if (numericWidth(ty) > 0) {
        let prefix = "int";
        if (unsignedInteger(ty)) { prefix = "uint"; }
        return prefix + toString(numericWidth(ty)) + "_t";
    }
    let base = pointerBase(ty);
    if (base != "") {
        let element = spelling(h, base, true);
        if (element == "") { return ""; }
        if (startsWith(ty, "*const ")) { return element + " const *"; }
        return element + " *";
    }
    let a = h.analysis;
    let t = a.tree;
    let id = 0;
    for (let i = 0; i < a.records.size(); i++) {
        let next = a.records.getOr(i, 0);
        if (declName(t, next) != ty) { continue; }
        if (id != 0) { return report(a, next, "Ambiguous C record name: " + ty); }
        id = next;
    }
    if (id == 0) { return report(a, 0, "Unsupported C ABI type: " + ty); }
    let kind = kindOf(t, id);
    if (kind == "EnumDecl") {
        let underlying = annotation(t, id, "underlying");
        if (underlying == "") { underlying = "Int"; }
        return spelling(h, underlying);
    }
    if (!cIdentifier(ty)) { return report(a, id, "Invalid C record name"); }
    let tag = "struct " + ty;
    if (kind == "UnionDecl") {
        if (!indirect) { return report(a, id, "Unsupported C union by value"); }
        tag = "union " + ty;
    }
    if (h.declared.add(id)) { h.tags.push(tag); }
    if (indirect || !h.defined.add(id)) { return tag; }
    let layout = recordLayout(a, id);
    let body = astNode(t, layout.body);
    let fields = "";
    for (let i = 0; i < body.count; i++) {
        let field = astAt(t, layout.body, i).child;
        let name = declName(t, field);
        if (!cIdentifier(name)) { return report(a, field, "Invalid C field name"); }
        fields = fields + "    " + spelling(h, recordField(t, layout, field)) + " " + name + ";\n";
    }
    if (fields == "") { return report(a, id, "Empty C record"); }
    h.definitions.push(tag + " {\n" + fields + "};\n");
    return tag;
}

// Public definitions use the Elite ABI for aggregates unless explicitly @c.
@private func aggregateType(a: Analysis, ty: String) -> Bool {
    if (startsWith(ty, "[") || startsWith(ty, "Fn(")) { return true; }
    if (scalarType(ty) || pointerBase(ty) != "") { return false; }
    for (let i = 0; i < a.records.size(); i++) {
        let id = a.records.getOr(i, 0);
        if (declName(a.tree, id) == ty) { return kindOf(a.tree, id) != "EnumDecl"; }
    }
    return false;
}

@private func prototype(h: HeaderTypes, fn: Int, counts: ElementIds, names: ElementIds) -> String {
    let a = h.analysis;
    let t = a.tree;
    let name = declName(t, fn);
    let params = parameters(t, fn);
    if (name == "main" || privateDecl(t, fn) || a.names.metadata.contains(fn)) { return ""; }
    if (params.size() > 0 && signatureType(a, params.getOr(0, 0), "type") == "Type") { return ""; }
    let overloaded = counts.getOr(name, 0) > 1;
    if (overloaded) { name = "elite_fn_" + encodeName(name); }
    let ret = signatureType(a, fn, "result");
    if (childOf(t, fn, "body") != 0 && !hasModifier(t, fn, "c") && !hasModifier(t, fn, "$variadic")) {
        let aggregate = aggregateType(a, ret);
        for (let i = 0; i < params.size(); i++) {
            if (aggregateType(a, signatureType(a, params.getOr(i, 0), "type"))) { aggregate = true; }
        }
        if (aggregate) { return report(a, fn, "Use @c for C exports: " + name); }
    }
    let result = spelling(h, ret);
    let args = "";
    if (params.size() == 0) { args = "void"; }
    for (let i = 0; i < params.size(); i++) {
        let p = params.getOr(i, 0);
        let ty = signatureType(a, p, "type");
        if (overloaded) {
            let code = encodeType(ty);
            if (code == "") { return report(a, p, "Unsupported C overload parameter: " + ty); }
            name = name + "_" + code;
        }
        if (ty == "Void") { return report(a, p, "Invalid C parameter in " + name); }
        if (i > 0) { args = args + ", "; }
        args = args + spelling(h, ty);
        if (cIdentifier(declName(t, p))) { args = args + " " + declName(t, p); }
    }
    if (!cIdentifier(name) || names.contains(name)) {
        return report(a, fn, "Invalid or duplicate C function name: " + name);
    }
    names.put(name, fn);
    if (hasModifier(t, fn, "$variadic")) { args = args + ", ..."; }
    return result + " " + name + "(" + args + ");\n";
}

func beforeTag(a: String, b: String) -> Bool { return a < b; }

func emitCHeader(lr: LR, bindings: Bindings, path: String, grammar: SourceFile) -> Int {
    let a = analysis(astTree());
    let files = makeSourceFiles();
    if (analyzeProject(lr, bindings, path, a, files, grammar) != 0) { return 1; }
    let root = canonicalPath(path).path;
    let directory = isDirectory(root);
    let counts = makeElementIds();
    let functions = makeSymbols();
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        let file = files.getOr(fileOf(a.tree, fn) - 1, SourceFile("", "", 0, makeLineStarts(), false));
        if (file.path != root && !(directory && parentPath(file.path) == root)) { continue; }
        let name = declName(a.tree, fn);
        counts.put(name, counts.getOr(name, 0) + 1);
        functions.push(fn);
    }
    let h = HeaderTypes(a, makeTypeParts(), makeAssigned(), makeAssigned(), makeTypeParts());
    let names = makeElementIds();
    let prototypes = "";
    for (let i = 0; i < functions.size(); i++) {
        prototypes = prototypes + prototype(h, functions.getOr(i, 0), counts, names);
        if (a.issues.size() != 0) {
            let issue = a.issues.getOr(0, Issue(0, ""));
            eprintln(path + ": " + issue.message);
            return 1;
        }
    }
    let text = "#pragma once\n#include <stdint.h>\n#include <stdbool.h>\n\n#ifdef __cplusplus\nextern \"C\" {\n#endif\n\n";
    h.tags.sortBy(beforeTag);
    for (let i = 0; i < h.tags.size(); i++) { text = text + h.tags.getOr(i, "") + ";\n"; }
    for (let i = 0; i < h.definitions.size(); i++) { text = text + h.definitions.getOr(i, ""); }
    if (!println(text + prototypes + "\n#ifdef __cplusplus\n}\n#endif")) { return 1; }
    return 0;
}
