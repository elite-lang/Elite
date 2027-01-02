import compiler.ir.flow;
import std.bitset;
import compiler.parser;
import compiler.implode;
// Execute only in tests. The driver itself only constructs and verifies SSA.
import bootstrap.flowtest;
import compiler.analysis;
import compiler.ast.Tree;
import compiler.grammar;
import compiler.ir.frontend;
import compiler.ir.lowering;
import compiler.sema.Model;
import compiler.sema.Project;
import compiler.source;
import std.process;
import std.io;

func main() -> Int {
    let grammar = makeSdfTable();
    let bindings = builtinBindings();
    let path = argument(0).text;
    if (loadSyntax(loadSource(path), grammar, bindings) != "") { return 1; }
    let a = analysis(astTree());
    let files = makeSourceFiles();
    if (analyzeProject(buildLR(grammar, bitSet(0)), bindings, argument(1).text, a, files) != 0) { return 2; }
    let program = scalarProgram();
    let check = lowerSource(a, files, program);
    if (!check.ok) { eprintln(check.message); return 3; }
    for (let i = 0; i < program.signatures.size(); i++) {
        let sig = program.signatures.getOr(i, ScalarSignature(-1, "", makeSlotTypes()));
        if (declName(a.tree, sig.binding) == "main") {
            return executeProgram(program, i, makeFlowQueue());
        }
    }
    return 4;
}
