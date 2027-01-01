import library.compiler.ir;

func answer() -> Int { return ((3 + 4) * (14 - 2)) >> 1; }

func main() -> Int {
    let fn = irFunction(irOf(answer));
    let expr = irReturnValue(irBody(fn)[0]);
    let folded = replaceIR(fn, expr, foldIRInt(expr));
    return irReturnValue(irBody(folded)[0]).value;
}
