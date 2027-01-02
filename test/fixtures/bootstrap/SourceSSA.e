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
import compiler.ir.flow;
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
    // Generic templates and metadata have no runtime body. Use the bound
    // signature, since declaration order need not match the emitted program.
    for (let i = 0; i < program.signatures.size(); i++) {
        let sig = program.signatures.getOr(i, ScalarSignature(-1, "", makeSlotTypes()));
        if (declName(a.tree, sig.binding) == "main") {
            return executeProgram(program, i, makeFlowQueue());
        }
    }
    return 4;
}
