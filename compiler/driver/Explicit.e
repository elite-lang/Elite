import compiler.driver.SSA;
import compiler.sema.Project;
import compiler.ast;
import compiler.parser;
import compiler.grammar;
import compiler.source;
import std.io;
import std.strings;

func failure(path: String, message: String) -> Int {
    eprintln(path + ": " + message);
    return 1;
}

func parseExplicit(cmd: String, grammarPath: String, path: String) -> Int {
    let grammar = loadSource(grammarPath);
    if (!grammar.ok) { return failure(grammarPath, "cannot read grammar"); }
    let linked = newGrammar();
    let error = linkGrammar(linked, grammar);
    if (error != "") { return failure(grammarPath, error); }
    if (cmd == "--ssa") { return dumpSourceSSA(linked, grammarPath, path); }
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
