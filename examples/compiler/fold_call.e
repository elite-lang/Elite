import library.compiler.ir;

func score(x: Int, y: Int) -> Int {
    let sum = x + y;
    let total = sum * 3;
    if (total >= 40) { return total; }
    return 12 / x;
}

func compute() -> Int { return score(0, 7 + 7); }

func main() -> Int {
    let fn = irFunction(irOf(compute));
    let call = irCall(irReturnValue(irStatement(irBody(fn), 0)));
    let result = foldIRCallInt(irFunction(irOf(score)), call);
    return result.value;
}
