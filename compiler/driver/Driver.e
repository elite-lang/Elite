import compiler.translater.Extensions;
import compiler.ir.typed.Model;
import compiler.driver.CHeader;
import compiler.codegen.llvm.Native;
import compiler.elp.AstCodec;
import compiler.package;
import compiler.driver.SSA;
import compiler.elp.Package;
import compiler.translater.Project;
import std.fs;
import compiler.parser.implode;
import compiler.ast;
import std.bitset;
import compiler.parser.sglr;
import compiler.parser.grammar;
import compiler.source;
import std.io;
import std.process;
import std.strings;

@private func failure(path: String, message: String) -> Int {
    eprintln(path + ": " + message);
    return 1;
}

@private func usage() -> String {
    return "usage: elite-bootstrap --help | --version | --inspect <package.elp> | --elp-ast <package.elp> <unit.e> | --repack-ast <input.elp> <output.elp> | --repack <input.elp> <output.elp> | [--diagnostics=plain|pretty] --check <entry> | --emit-c-header <entry> | --check <entry> [--types] | --check <grammar> <entry> | --types <grammar> <entry> | [-O|-O0|-O1|-O2|-O3] --run [--load library] <input> [-- args...] | --typed-ir <grammar> <entry> | --ssa <grammar> <entry> | [-O|-O0|-O1|-O2|-O3] --emit-llvm <grammar> <entry> | [-O|-O0|-O1|-O2|-O3] --build <grammar> <entry> -o <output> | --tree <grammar> <file> | --ast <grammar> <file> [-- <file>...] | --recover <grammar> <file> | --sources <directory> | --locate <file> <byte-offset> | --span <file> <start> <end> | --deps <entry> | --syntax <file> | --syntax-imports <file> | --link-syntax <root> [<module>...] [--start <sort>] | --lr <root> [<module>...] [--start <sort>] | --parse <grammar> <file> [<module>...] [--start <sort>] [--recover <budget>] [--tree | --ast] [--scope <module> <begin> <end>]... [-- <file>...]";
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

@private func parseFile(table: LR, path: String, budget: Int, tree: Bool, ast: Bool, bindings: Bindings, ranges: SyntaxScopes, repairsOnly: Bool, base: String) -> Int {
    let file = loadSource(path);
    if (!file.ok) { return failure(path, "cannot read source"); }
    if (ast && base != "" && find(view(file.text), "import") >= 0) {
        let sites = makeSyntaxSites();
        if (scanImports(view(file.text), makeSourceImports(), sites, path, file.path) < 0 && sites.size() > 0) {
            let a = analysis(astTree());
            let result = loadExtended(a, indexSource("Elite.e", base), makeSdfNames(), file, 0, sites, "", makeSyntaxExtensions(), path, makeSourceFiles());
            if (result.error != "") { return failure(path, result.error); }
            if (!println(astPrint(a.tree, result.id))) { return 1; }
            return 0;
        }
    }
    let parsed = parseScoped(table, file.text, budget, ranges);
    if (parsed.roots.size() == 0) {
        return failure(formatLocation(file, locate(file, parsed.offset)), "unexpected input");
    }
    if (parsed.table.recovery.size() > 0) {
        if (!println(repairReport(parsed, repairsOnly))) { return 1; }
        return 0;
    }
    let conflict = ambiguityOffset(parsed);
    if (conflict >= 0) {
        return failure(formatLocation(file, locate(file, conflict)), "ambiguous input");
    }
    if (ast) {
        let nodes = astTree();
        let result = implode(nodes, parsed, file.text, 0, bindings);
        if (result.id == 0) { eprintln(result.error); return 1; }
        let output = astPrint(nodes, result.id);
        if (output == "") { return failure(path, "cannot print AST"); }
        if (!println(output)) { return 1; }
        return 0;
    }
    if (tree) {
        if (!println(printTree(parsed, file.text))) { return 1; }
        return 0;
    }
    if (!println("accepted")) { return 1; }
    return 0;
}

func runDriver() -> Int {
    let count = argCount();
    let cmd = argument(0).text;
    let firstArg = count;
    let level = -1;
    let args = makeSourceNames();
    if (cmd == "--run" || cmd == "--build" || cmd == "--emit-llvm" || startsWith(cmd, "-O")) {
        for (let i = 0; i < count; i++) {
            let arg = argument(i).text;
            if (arg == "--" && args.getOr(0, "") == "--run") { firstArg = i + 1; break; }
            if (arg == "-O0") { level = 0; }
            else if (arg == "-O" || arg == "-O1") { level = 1; }
            else if (arg == "-O2") { level = 2; }
            else if (arg == "-O3") { level = 3; }
            else if (startsWith(arg, "-O")) {
                eprintln("expected -O or -O0 through -O3");
                return 2;
            } else {
                args.push(arg);
                if ((arg == "-o" || arg == "--load") && i + 1 < count) {
                    i++;
                    args.push(argument(i).text);
                }
            }
        }
        count = args.size();
        cmd = args.getOr(0, "");
        if (cmd != "--run" && cmd != "--build" && cmd != "--emit-llvm") { eprintln(usage()); return 2; }
    }
    let build = count == 5 && cmd == "--build" && args.getOr(3, "") == "-o" && args.getOr(4, "") != "";
    let run = cmd == "--run";
    if (run && getEnv("ELITE_TARGET_TRIPLE").value != "") { eprintln("Cross targets cannot run in the host JIT"); return 1; }
    let input = 1;
    let style = "";
    if (cmd == "--diagnostics=pretty" || cmd == "--diagnostics=plain") {
        if (count != 3 || argument(1).text != "--check") { eprintln(usage()); return 2; }
        style = "plain";
        if (cmd == "--diagnostics=pretty") { style = "pretty"; }
        cmd = "--check";
        input = 2;
    }
    let library = "";
    if (run) {
        if (args.getOr(1, "") == "--load") {
            library = args.getOr(2, "");
            input = 3;
        }
        if (count != input + 1) {
            eprintln(usage());
            return 2;
        }
    }
    let implicit = run || style != "" || (cmd == "--emit-c-header" && count == 2) || (cmd == "--check" && (count == 2 || (count == 3 && argument(2).text == "--types")));
    if (build || implicit || (count == 3 && (cmd == "--typed-ir" || cmd == "--ssa" || cmd == "--emit-llvm" || cmd == "--types"
        || (cmd == "--check" && !startsWith(argument(2).text, "--"))))) {
        let grammar = indexSource("Elite.e", "");
        let entry = args.getOr(input, argument(input).text);
        if (implicit) { grammar = indexSource("Elite.e", eliteGrammar()); }
        else {
            if (extension(entry) != ".e") { return failure(entry, "expected .e syntax source"); }
            grammar = loadSource(entry);
            if (!grammar.ok) { return failure(entry, "cannot read grammar"); }
            entry = args.getOr(2, argument(2).text);
        }
        let table = makeSdfTable();
        let bindings = builtinBindings();
        let error = loadSyntax(grammar, table, bindings);
        if (error != "") { return failure(grammar.path, error); }
        let lr = buildLR(table, bitSet(0));
        if (run || build || cmd == "--typed-ir" || cmd == "--ssa" || cmd == "--emit-llvm") {
            let output = "";
            if (build) { output = args.getOr(4, ""); }
            return processSSA(lr, bindings, entry, ScalarOptions(cmd, output, library, firstArg, level), grammar);
        }
        if (cmd == "--emit-c-header") { return emitCHeader(lr, bindings, entry, grammar); }
        let dump = cmd == "--types" || (implicit && input == 1 && count == 3);
        if (style == "" && implicit && !dump) { style = "plain"; }
        return analyzeEntry(lr, bindings, entry, dump, grammar, style);
    }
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
    let standalone = (count == 3 && (cmd == "--tree" || cmd == "--recover")) ||
        (cmd == "--ast" && (count == 3 || (count > 3 && argument(3).text == "--")));
    if (standalone || (count >= 2 && (cmd == "--link-syntax" || cmd == "--lr")) || (count >= 3 && cmd == "--parse")) {
        let scope = makeScope();
        if (extension(argument(1).text) != ".e") { return failure(argument(1).text, "expected .e syntax source"); }
        let rootFile = loadSource(argument(1).text);
        if (!rootFile.ok) { return failure(rootFile.path, "cannot read grammar"); }
        let root = readSdf(rootFile);
        let error = registerSdf(scope, root);
        let start = "";
        let first = 2;
        let extra = count;
        let budget = 0;
        let tree = cmd == "--tree";
        let ast = cmd == "--ast";
        let ranges = makeSyntaxScopes();
        if (cmd == "--parse" || standalone) { first = 3; }
        if (cmd == "--recover") { budget = 2; }
        if (standalone && error == "") {
            error = registerImports(scope, root, parentPath(absolutePath(rootFile.path).path));
        }
        for (let i = first; i < count && error == ""; i++) {
            let path = argument(i).text;
            if (path == "--" && ast) {
                extra = i + 1;
                if (extra == count || ranges.size() > 0) { eprintln(usage()); return 2; }
                break;
            }
            if (path == "--scope" && cmd == "--parse") {
                if (i + 3 >= count) { eprintln(usage()); return 2; }
                let begin = parseInt(argument(i + 2).text);
                let end = parseInt(argument(i + 3).text);
                if (!begin.ok || !end.ok || begin.value < 0 || end.value < begin.value) {
                    eprintln(usage());
                    return 2;
                }
                ranges.push(SyntaxRange(argument(i + 1).text, begin.value, end.value));
                i += 3;
                continue;
            }
            if (path == "--ast" && cmd == "--parse") { ast = true; continue; }
            if (path == "--tree" && cmd == "--parse") { tree = true; continue; }
            if (path == "--start" || (path == "--recover" && cmd == "--parse")) {
                i++;
                if (i >= count) { eprintln(usage()); return 2; }
                if (path == "--start") { start = argument(i).text; }
                else {
                    let limit = parseInt(argument(i).text);
                    if (!limit.ok || limit.value < 0) { eprintln(usage()); return 2; }
                    budget = limit.value;
                }
                continue;
            }
            if (extension(path) != ".e") { return failure(path, "expected .e syntax source"); }
            let file = loadSource(path);
            if (!file.ok) { return failure(path, "cannot read grammar"); }
            error = registerSdf(scope, readSdf(file));
        }
        if (ast && (tree || budget > 0)) { eprintln(usage()); return 2; }
        let table = makeSdfTable();
        if (error == "") { error = compileSdf(scope, root, start, table); }
        if (error != "") { eprintln(error); return 1; }
        if (cmd == "--parse" || standalone) {
            let bindings = makeBindings();
            if (ast) {
                bindings = builtinBindings();
                error = extensionBindings(bindings, scope, root, table, standalone);
                if (error != "") { eprintln(error); return 1; }
            }
            let base = "";
            if (standalone && root.name == "Elite") { base = rootFile.text; }
            let lr = buildLR(table, bitSet(0));
            let status = parseFile(lr, argument(2).text, budget, tree, ast, bindings, ranges, cmd == "--recover", base);
            for (let i = extra; i < count && status == 0; i++) {
                status = parseFile(lr, argument(i).text, 0, false, true, bindings, ranges, false, base);
            }
            return status;
        }
        if (cmd == "--lr") {
            if (!println(dumpLR(buildLR(table, bitSet(0))))) { return 1; }
            return 0;
        }
        if (!println(dumpTable(table))) { return 1; }
        return 0;
    }
    if (count == 2 && (cmd == "--syntax" || cmd == "--syntax-imports")) {
        let path = argument(1).text;
        if (extension(path) != ".e") { return failure(path, "expected .e syntax source"); }
        let file = loadSource(path);
        if (!file.ok) { return failure(path, "cannot read grammar"); }
        let grammar = readSdf(file);
        if (cmd == "--syntax-imports") {
            let imports = makeSdfWords();
            let issue = extensionImports(grammar, imports);
            if (issue != "") { eprintln(issue); return 1; }
            for (let i = 0; i < imports.size(); i++) {
                if (!println(imports.getOr(i, ""))) { return 1; }
            }
            return 0;
        }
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
    if (count == 3 && cmd == "--locate") { return location(argument(1).text, argument(2).text); }
    if (count == 4 && cmd == "--span") {
        return showSpan(argument(1).text, argument(2).text, argument(3).text);
    }
    eprintln(usage());
    return 2;
}
