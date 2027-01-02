import std.bitset;
import compiler.parser.sglr;
import compiler.parser.implode;
// Execute only in tests. The driver itself only constructs and verifies SSA.
import test.fixtures.bootstrap.flowtest;
import compiler.analysis.dataflow;
import compiler.ast.Tree;
import compiler.parser.grammar;
import compiler.translater.Source;
import compiler.ir.ssa.Scalar;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.translater.Project;
import compiler.source;
import std.process;
import std.io;

func main() -> Int {
    let grammar = makeSdfTable();
    let bindings = builtinBindings();
    let path = argument(0).text;
    let base = loadSource(path);
    if (loadSyntax(base, grammar, bindings) != "") { return 1; }
    let a = analysis(astTree());
    let files = makeSourceFiles();
    if (analyzeProject(buildLR(grammar, bitSet(0)), bindings, argument(1).text, a, files, base) != 0) { return 2; }
    let program = scalarProgram();
    let check = lowerSource(a, files, program);
    if (!check.ok) { eprintln(check.message); return 3; }
    for (let i = 0; i < a.functions.size(); i++) {
        if (declName(a.tree, a.functions.getOr(i, 0)) == "main") {
            return executeProgram(program, i, makeFlowQueue());
        }
    }
    return 4;
}
