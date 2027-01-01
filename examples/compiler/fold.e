import library.compiler.ir;

func answer() -> Int { return ((3 + 4) * (14 - 2)) >> 1; }

func main() -> Int {
    let fn = irFunction(irOf(answer));
    let expr = irReturnValue(irStatement(irBody(fn), 0));
    let folded = replaceIR(fn, expr, foldIRInt(expr));
    return irReturnValue(irStatement(irBody(folded), 0)).value;
}
