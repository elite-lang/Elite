import compiler.elp.AstCodec;
import compiler.driver.SSA;
import compiler.elp.Package;
import compiler.sema.Project;
import compiler.ast;
import compiler.parser;
import compiler.grammar;
import compiler.source;
import compiler.package;
import std.io;
import std.process;
import std.strings;

@private func usage() -> String {
    return "usage: elite-bootstrap --help | --version | --inspect <package.elp> | --elp-ast <package.elp> <unit.e> | --repack-ast <input.elp> <output.elp> | --repack <input.elp> <output.elp> | --sources <directory> | --locate <file> <byte-offset> | --span <file> <start> <end> | --deps <entry> | --sdf <file> | --parse <grammar> <file> | --tree <grammar> <file> | --ast <grammar> <file> | --recover <grammar> <file> | --check <grammar> <entry> | --types <grammar> <entry> | --ssa <grammar> <entry> | --emit-llvm <grammar> <entry>";
}

@private func failure(path: String, message: String) -> Int {
    eprintln(path + ": " + message);
    return 1;
}

@private func sources(root: String) -> Int {
    let names = makeSourceNames();
    if (!collectSources(root, names)) { return failure(root, "cannot enumerate sources"); }
    for (let i = 0; i < names.size(); i++) {
        if (!println(names.getOr(i, ""))) { return 1; }
    }
    return 0;
}

@private func location(path: String, input: String) -> Int {
    let offset = parseInt(input);
    if (!offset.ok || offset.value < 0) {
        eprintln("expected a non-negative byte offset");
        return 2;
    }
    let file = loadSource(path);
    if (!file.ok) { return failure(path, "cannot read source"); }
    let pos = locate(file, offset.value);
    if (pos.line == 0) { return failure(path, "offset past end of file"); }
    if (!println(formatLocation(file, pos))) { return 1; }
    return 0;
}

@private func showSpan(path: String, first: String, last: String) -> Int {
    let start = parseInt(first);
    let end = parseInt(last);
    if (!start.ok || !end.ok || start.value < 0 || end.value < start.value) {
        eprintln("expected a byte range with 0 <= start <= end");
        return 2;
    }
    let files = makeSourceFiles();
    let id = addSource(files, loadSource(path));
    if (id == 0) { return failure(path, "cannot read source"); }
    let span = resolveSpan(files, SourceSpan(id, start.value, end.value));
    if (!span.ok) { return failure(path, "offset past end of file"); }
    if (!println(formatSpan(span))) { return 1; }
    return 0;
}

@private func parseFile(cmd: String, grammarPath: String, path: String) -> Int {
    let grammar = loadSource(grammarPath);
    if (!grammar.ok) { return failure(grammarPath, "cannot read grammar"); }
    let linked = newGrammar();
    let error = linkGrammar(linked, grammar);
    if (error != "") {
        if (cmd == "--parse") { return failure(grammarPath, "invalid or unsupported grammar"); }
        return failure(grammarPath, error);
    }
    if (cmd == "--ssa" || cmd == "--emit-llvm") {
        return dumpSourceSSA(linked, grammarPath, path, cmd == "--emit-llvm");
    }
    if (cmd == "--check" || cmd == "--types") { return analyzeEntry(linked, grammarPath, path, cmd == "--types"); }
    let file = loadSource(path);
    if (!file.ok) { return failure(path, "cannot read source"); }
    let parsed = parseGuarded(linked.rules, file.text, linked.guards);
    if (!parsed.accepted && cmd == "--recover") {
        let recovery = newGrammar(true);
        let problem = linkGrammar(recovery, grammar);
        if (problem != "") { return failure(grammarPath, problem); }
        let result = parseGuarded(recovery.rules, file.text, recovery.guards);
        let report = repairReport(result, recovery.repairs, 2);
        if (report != "") {
            if (!print(report)) { return 1; }
            return 0;
        }
    }
    if (!parsed.accepted) {
        return failure(formatLocation(file, locate(file, parsed.offset)), "unexpected input");
    }
    let conflict = grammarConflict(linked, parsed);
    if (conflict >= 0) {
        return failure(formatLocation(file, locate(file, conflict)), "ambiguous input");
    }
    if (cmd == "--ast" || cmd == "--tree") {
        let ctx = Implosion(linked, parsed.graph, file.text, astTree(), cmd == "--ast", 1);
        let args = makeAstValues();
        let problem = implodeUnique(ctx, parsed, args);
        if (problem != "") { return failure(path, problem); }
        if (ctx.typed) {
            let root = args.getOr(0, astText("", ""));
            if (args.size() != 1 || root.child == 0) { return failure(path, "expected one AST root"); }
            let output = astPrint(ctx.tree, root.child);
            if (output == "" || !println(output)) { return 1; }
        } else if (!println(treeText(args))) { return 1; }
        return 0;
    }
    if (!println("accepted")) { return 1; }
    return 0;
}

func runDriver() -> Int {
    let count = argCount();
    let cmd = argument(0).text;
    if (count == 1 && cmd == "--help") {
        if (!println(usage())) { return 1; }
        return 0;
    }
    if (count == 1 && cmd == "--version") {
        if (!println("Elite bootstrap driver B0")) { return 1; }
        return 0;
    }
    if ((count == 2 && cmd == "--inspect") || (count == 3 && (cmd == "--repack" || cmd == "--elp-ast" || cmd == "--repack-ast"))) {
        let path = argument(1).text;
        let pkg = readElp(path);
        if (pkg.error != "") { return failure(path, "ELP: " + pkg.error); }
        if (cmd == "--inspect") {
            if (!inspectElp(pkg)) { return failure(path, "cannot print directory"); }
            return 0;
        }
        if (cmd == "--elp-ast") {
            let key = "ast/" + argument(2).text;
            let records = pkg.records;
            for (let i = 0; i < records.size(); i++) {
                let row = records.getOr(i, emptyRecord());
                if (row.key != key) { continue; }
                let image = decodeAst(pkg, row);
                if (image.error != "") { return failure(path, key + ": " + image.error); }
                let text = astPrint(image.tree, image.root);
                if (text == "" || !println(text)) { return failure(path, "cannot print AST"); }
                return 0;
            }
            return failure(path, "missing " + key);
        }
        let output = argument(2).text;
        if (cmd == "--repack-ast") {
            let problem = repackAst(pkg, output);
            if (problem != "") { return failure(path, problem); }
            return 0;
        }
        let error = writeElp(output, pkg.bytes.state.data, pkg.records);
        if (error != "") { return failure(output, "ELP: " + error); }
        return 0;
    }
    if (count == 2 && cmd == "--sdf") {
        let path = argument(1).text;
        let file = loadSource(path);
        if (!file.ok) { return failure(path, "cannot read grammar"); }
        let grammar = readSdf(file);
        let error = validateSdf(file, grammar);
        if (error != "") { eprintln(error); return 1; }
        if (!println(dumpSdf(grammar))) { return 1; }
        return 0;
    }
    if (count == 2 && cmd == "--deps") {
        let order = makeSourceNames();
        let files = makeSourceFiles();
        let error = loadPackage(argument(1).text, files, makePackageGraph(), order);
        if (error != "") { eprintln(error); return 1; }
        for (let i = 0; i < order.size(); i++) {
            if (!println(order.getOr(i, ""))) { return 1; }
        }
        return 0;
    }
    if (count == 2 && cmd == "--sources") { return sources(argument(1).text); }
    if (count == 3 && (cmd == "--parse" || cmd == "--tree" || cmd == "--ast" || cmd == "--recover"
        || cmd == "--check" || cmd == "--types" || cmd == "--ssa" || cmd == "--emit-llvm")) {
        return parseFile(cmd, argument(1).text, argument(2).text);
    }
    if (count == 3 && cmd == "--locate") { return location(argument(1).text, argument(2).text); }
    if (count == 4 && cmd == "--span") {
        return showSpan(argument(1).text, argument(2).text, argument(3).text);
    }
    eprintln(usage());
    return 2;
}
