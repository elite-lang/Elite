import test.fixtures.bootstrap.flowtest;
import compiler.translater.Reflection;
import compiler.ir.ssa.Scalar;
import compiler.ir.flow;
import compiler.analysis.dataflow;

func bits(x: Int) -> Int {
    let mix = ((~x & 31) | (x << 3)) ^ (x >> 2);
    return mix + (-x / 3) - (x % 5);
}

func flags(x: Int) -> Bool {
    return (!(x < 0) == (x > 2)) != (x == 0);
}

func main() -> Int {
    let arithmetic = scalarFlow();
    let logical = scalarFlow();
    if (!lowerScalar(projectFlow(irOf(bits)).text, arithmetic).ok) { return 1; }
    if (!lowerScalar(projectFlow(irOf(flags)).text, logical).ok) { return 2; }
    for (let x = -9; x <= 9; x++) {
        if (execute(arithmetic, x) != bits(x)) { return 3; }
        if ((execute(logical, x) == 1) != flags(x)) { return 4; }
    }
    let blocks = makeFlowBlocks();
    blocks.push(returnValueId(1));
    let code = makeInstructions();
    code.push(intValue(0, 7));
    code.push(unaryValue(0, "Not", 0));
    if (verifySSA(blocks, code, "Bool").ok) { return 5; }
    code.set(1, unaryValue(0, "Negate", 1));
    if (verifySSA(blocks, code, "Int").ok) { return 6; }
    code.set(1, binaryValue(0, "Complement", "Int", 0, 0));
    if (verifySSA(blocks, code, "Int").ok) { return 7; }
    code.set(1, unaryValue(0, "Complement", 0));
    if (!verifySSA(blocks, code, "Int").ok) { return 8; }
    return 0;
}
