import test.fixtures.bootstrap.flowtest;
import compiler.ir.ssa.Scalar;
import compiler.ir.flow;
import compiler.analysis.dataflow;
import library.compiler.ir;
import compiler.translater.Reflection;

// Two continue arms and fallthrough merge before the step. Each break
// carries the value written by its own deferred action.
func transfers(n: Int) -> Int {
    let total = 0;
    for (let i = 0; i < n; i++) {
        defer total = total + 1;
        if (i < 1) { continue; }
        if (i < 2) { total = total + 3; continue; }
        if (i > 6) { break; }
        if (i > 3 && n < 8) { total = total + 5; break; }
        total = total + i;
    }
    return total;
}

func main() -> Int {
    let p0 = projectFlow(irOf(transfers));
    let graph0 = scalarFlow();
    if (!lowerScalar(p0.text, graph0).ok) { return 1; }
    for (let x = 0; x <= 12; x++) {
        if (execute(graph0, x) != transfers(x)) { return 3; }
    }
    return 0;
}
