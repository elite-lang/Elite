import compiler.lr.sema.Model;
import compiler.lr.sema.Check;
import compiler.lr.sema.Elite;
import compiler.ast.Tree;
import compiler.lr.grammar;
import compiler.grammar.Reader;
import compiler.grammar.Validate;
import compiler.implode;
import compiler.lr.parser;
import compiler.source;
import compiler.package;
import std.bitset;
import std.strings;

func checkPackage(entry: String, m: SemanticModel) -> String {
    let order = makeSourceNames();
    let failure = loadPackage(entry, m.files, m.graph, order);
    if (failure != "") { return failure; }
    let module = readSdf(indexSource("Elite.sdf3", eliteGrammar()));
    let scope = makeScope();
    let table = makeSdfTable();
    failure = registerSdf(scope, module);
    if (failure != "") { return failure; }
    failure = compileSdf(scope, module, "", table);
    if (failure != "") { return failure; }
    let lr = buildLR(table, bitSet(0));
    let bindings = builtinBindings();
    let policy = inferencePolicy();
    for (let i = 0; i < order.size(); i++) {
        let name = order.getOr(i, "");
        let unit = PackageUnit("", 0, makeDependencies());
        for (let j = 0; j < m.graph.size(); j++) {
            unit = m.graph.getOr(j, unit);
            if (unit.name == name) { break; }
        }
        if (unit.fileId == 0) { return "Unsupported embedded module: " + name; }
        let file = sourceFor(m, unit.fileId);
        if (name == "inference/rules.e" || endsWith(name, "/inference/rules.e")) {
            if (file.text != policy) { return "Unsupported custom inference policy: " + name; }
            continue;
        }
        let parsed = parseBytes(lr, file.text, 0);
        if (parsed.roots.size() == 0) { return formatLocation(file, locate(file, parsed.offset)) + ": unexpected input"; }
        let result = implode(m.tree, parsed, file.text, unit.fileId, bindings);
        if (result.id == 0) { return name + ": " + result.error; }
        collectDecls(m, result.id, unit.fileId, "", "");
        if (m.errors.size() > 0) { return m.errors.getOr(0, ""); }
    }
    return analyze(m);
}

func dumpTypes(m: SemanticModel) -> String {
    let out = stringBuilder();
    for (let i = 0; i < m.types.size(); i++) {
        let id = m.types.keyOr(i, 0);
        let kind = kindOf(m, id);
        let name = declName(m, id);
        if (kind == "CallExpr") { name = spelling(m, child(m, id, "callee")); }
        else if (kind == "Identifier") { name = scalar(m, id, "name"); }
        if (name == "") { continue; }
        if (out.size() > 0) { out.append("\n"); }
        out.append(position(m, id) + " " + kind + " " + name + " : " + m.types.getOr(id, ""));
        let target = m.targets.getOr(id, 0);
        if (target > 0) { out.append(" -> " + position(m, target)); }
    }
    return out.toString();
}
