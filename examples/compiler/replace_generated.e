import library.compiler.ir;
func main() -> Int {
    let b = irNewFunction(Int);
    let x = b.parameter(Int);
    b.ret(b.binary("+", x, b.constant(1)));
    let fn = irFunction(b.build());
    let sum = irBinary(irReturnValue(irStatement(irBody(fn), 0)));
    let other = functionOf(replaceIR(fn, sum.right, sum.left));
    return other(21);
}
