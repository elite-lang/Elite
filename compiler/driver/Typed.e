import compiler.ir.typed.Model;
import compiler.translater.Project;
import compiler.source;
import compiler.ir.typed.Module;
import compiler.translater.typed.Build;
import compiler.translater.declarations.Generics;
import compiler.translater.declarations.Scope;
import std.io;
import std.strings;

@private func digits(n: Int64) -> String {
    if (n < Int64(10)) { return toString(Int(n)); }
    return digits(n / Int64(10)) + toString(Int(n % Int64(10)));
}

@private func fields(items: IRFields) -> String {
    let out = "";
    for (let i = 0; i < items.size(); i++) {
        let f = items.getOr(i, IRField(0, "", 0));
        if (i > 0) { out = out + ", "; }
        out = out + f.name + ":t" + toString(f.ty);
    }
    return out;
}

@private func dump(m: TypedModule) -> Void {
    for (let i = 1; i <= m.types.size(); i++) {
        let ty = typeAt(m, i);
        let line = "t" + toString(i) + " = " + ty.kind + " " + ty.name;
        if (ty.decl != 0) { line = line + " @" + toString(ty.decl) + " {" + fields(ty.fields) + "}"; }
        if (ty.element != 0) { line = line + " element=t" + toString(ty.element); }
        if (ty.kind == "array") { line = line + " count=" + toString(ty.extent); }
        println(line);
    }
    for (let i = 1; i <= m.places.size(); i++) {
        let p = placeAt(m, i);
        let line = "p" + toString(i) + ":t" + toString(p.ty) + " = " + p.kind;
        if (p.base != 0) { line = line + " p" + toString(p.base); }
        if (p.input != 0) { line = line + " %" + toString(p.input); }
        if (p.kind == "field") { line = line + " #" + toString(p.field); }
        if (p.decl != 0) { line = line + " @" + toString(p.decl); }
        if (p.writable) { line = line + " rw"; } else { line = line + " ro"; }
        println(line);
    }
    let next = 1;
    for (let i = 0; i < m.functions.size(); i++) {
        let fn = m.functions.getOr(i, Function(0, "", 0, makeIRFields(), makeIRIds()));
        println("func @" + toString(fn.decl) + " " + fn.name + "(" + fields(fn.params) + ") -> t" + toString(fn.result));
        for (let j = 0; j < fn.body.size(); j++) {
            let end = fn.body.getOr(j, 0);
            while (next <= end) {
                let v = valueAt(m, next);
                let line = "  %" + toString(next) + ":t" + toString(v.ty) + " = " + v.op;
                if (v.op == "literal") { line = line + " " + digits(v.literal); }
                if (v.op == "string") { line = line + " #" + digits(v.literal); }
                if (v.decl != 0) { line = line + " @" + toString(v.decl); }
                if (v.place != 0) { line = line + " p" + toString(v.place); }
                for (let k = 0; k < v.operands.size(); k++) {
                    line = line + " %" + toString(v.operands.getOr(k, 0));
                }
                println(line);
                next++;
            }
        }
    }
}

func dumpTypedIR(a: Analysis, files: SourceFiles, path: String) -> Int {
    specializeInstances(a);
    let kept = makeSymbols();
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (!inferencePolicyFunction(a, fn) || endsWith(path, "/inference/rules.e") || endsWith(path, "inference/rules.e")) {
            kept.push(fn);
        }
    }
    let view = Analysis(a.cells, a.captures, a.meta, a.names, a.rules, a.instances, a.calls, a.imports, a.policies, a.tree, a.types,
                        a.bindings, kept, a.records, a.layouts, a.constants, a.issues, a.clones, a.owners, a.providers, a.lives, a.revisions, a.templates);
    let m = typedModule();
    if (!buildTyped(view, m)) {
        let issue = view.issues.getOr(0, Issue(0, "Cannot build Typed IR"));
        if (issue.node == 0) { eprintln(path + ": " + issue.message); }
        else { eprintln(locationOf(view, files, issue.node) + ": " + issue.message); }
        return 1;
    }
    dump(m);
    return 0;
}
