import test.fixtures.bootstrap.flowtest;
import test.fixtures.bootstrap.callgraph.left;
import test.fixtures.bootstrap.callgraph.right;
import compiler.ir.ssa.Scalar;
import compiler.analysis.dataflow;
import compiler.translater.Reflection;

// Both paths share test.fixtures.bootstrap.callgraph.left.apply. The two private adjust symbols must stay distinct.
func entry(n: Int) -> Int {
    return test.fixtures.bootstrap.callgraph.left.apply(test.fixtures.bootstrap.callgraph.right.apply(n)) + test.fixtures.bootstrap.callgraph.left.apply(n);
}

func unrelated(n: Int) -> Int { return n / 2; }

func main() -> Int {
    let projected = projectProgram(irOf(entry));
    if (projected.count != 5) { return 1; }
    let program = scalarProgram();
    if (!lowerProjected(projected.text, program).ok) { return 2; }
    if (program.bodies.size() != 5) { return 3; }
    for (let x = 0; x < 10; x++) {
        let args = makeFlowQueue();
        args.push(x);
        if (executeProgram(program, 0, args) != entry(x)) { return 4; }
    }
    return 0;
}
