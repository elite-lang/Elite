import library.compiler.ir;

func increment(x: Int) -> Int { return x + 1; }
func compute(x: Int) -> Int { return increment(x) + 1; }

func main() -> Int {
    let fn = irFunction(irOf(compute));
    let sum = irBinary(irReturnValue(irStatement(irBody(fn), 0)));
    let generated = functionOf(replaceIR(fn, sum.right, sum.left));
    if (compute(20) != 22) { return 0; }
    return generated(20);
}
