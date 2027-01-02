import library.compiler.ir;

func add(n: Int) -> Int {
    if (n > 0) { return n + 2; }
    return 0;
}

func main() -> Int {
    let fn = irFunction(irOf(add));
    let branch = irIf(irStatement(irBody(fn), 0));
    let sum = irBinary(irReturnValue(irStatement(branch.thenBranch, 0)));
    if (fn.parameterCount == 1 && !branch.hasElseBranch && sum.right.isConstant) {
        return add(38) + sum.right.value;
    }
    return 0;
}
