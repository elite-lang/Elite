import test.fixtures.bootstrap.flowtest;
import compiler.ir.ssa.Scalar;
import compiler.ir.flow;
import compiler.analysis.dataflow;
import library.compiler.ir;
import compiler.translater.Reflection;

func nested(n: Int) -> Int {
    let result = 0;
    while (result < n) {
        do {
            result = result + 1;
            if (result < 2) { continue; }
            break;
        } while (result < n);
        if (result > 5) { break; }
    }
    return result;
}

func once(n: Int) -> Int {
    let result = n;
    do {
        defer result = result + 2;
        if (n < 2) { return result; }
        break;
    } until (false);
    return result;
}

func main() -> Int {
    let p0 = projectFlow(irOf(nested));
    let graph0 = scalarFlow();
    if (!lowerScalar(p0.text, graph0).ok) { return 1; }
    let p1 = projectFlow(irOf(once));
    let graph1 = scalarFlow();
    if (!lowerScalar(p1.text, graph1).ok) { return 2; }
    for (let x = 0; x <= 12; x++) {
        if (execute(graph0, x) != nested(x)) { return 3; }
        if (execute(graph1, x) != once(x)) { return 4; }
    }
    return 0;
}
