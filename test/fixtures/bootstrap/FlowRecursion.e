import test.fixtures.bootstrap.flowtest;
import compiler.ir.ssa.Scalar;
import compiler.ir.flow;
import compiler.analysis.dataflow;
import compiler.translater.Reflection;

func even(n: Int) -> Bool {
    if (n == 0) { return true; }
    return odd(n - 1);
}
func odd(n: Int) -> Bool {
    if (n == 0) { return false; }
    return even(n - 1);
}
func sumTo(n: Int) -> Int {
    if (n <= 0) { return 0; }
    return n + sumTo(n - 1);
}

func main() -> Int {
    let mutual = projectProgram(irOf(odd));
    let recursive = projectProgram(irOf(sumTo));
    if (mutual.count != 2 || recursive.count != 1) { return 1; }
    let parity = scalarProgram();
    let sums = scalarProgram();
    if (!lowerProjected(mutual.text, parity).ok || !lowerProjected(recursive.text, sums).ok) { return 4; }
    for (let i = 0; i < 12; i++) {
        let args = makeFlowQueue();
        args.push(i);
        if ((executeProgram(parity, 0, args) == 1) != odd(i)) { return 2; }
        if (executeProgram(sums, 0, args) != sumTo(i)) { return 3; }
    }
    return 0;
}
