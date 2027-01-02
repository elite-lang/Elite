import test.fixtures.bootstrap.flowtest;
import compiler.ir.ssa.Scalar;
import compiler.ir.flow;
import compiler.analysis.dataflow;
import library.compiler.ir;
import compiler.translater.Reflection;

func postTests(n: Int) -> Int {
    let i = 0;
    let total = 0;
    do {
        defer i = i + 1;
        if (i < 2) { continue; }
        total = total + i;
    } until (i > n);
    do {
        total = total + 1;
        if (total > 8) { break; }
    } while (total < n);
    return total + i;
}

func main() -> Int {
    let p0 = projectFlow(irOf(postTests));
    let graph0 = scalarFlow();
    if (!lowerScalar(p0.text, graph0).ok) { return 1; }
    for (let x = 0; x <= 12; x++) {
        if (execute(graph0, x) != postTests(x)) { return 3; }
    }
    return 0;
}
