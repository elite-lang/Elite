import bootstrap.flowtest;
import compiler.ir.lowering;
import compiler.ir.flow;
import compiler.analysis;
import compiler.ir.bridge;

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
    let a = projectFlow(irOf(even));
    let b = projectFlow(irOf(odd));
    let c = projectFlow(irOf(sumTo));
    let sources = makeProjections();
    sources.push(b.text);
    sources.push(c.text);
    sources.push(a.text);
    let program = scalarProgram();
    if (!lowerProgram(sources, program).ok) { return 1; }
    for (let i = 0; i < 12; i++) {
        let args = makeFlowQueue();
        args.push(i);
        if ((executeProgram(program, 0, args) == 1) != odd(i)) { return 2; }
        if (executeProgram(program, 1, args) != sumTo(i)) { return 3; }
    }
    return 0;
}
