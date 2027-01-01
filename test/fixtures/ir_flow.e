import compiler.ir;

func choose(x: Int) -> Int {
    if (x < 0) { return -x; } else { return x + 2; }
}

func count(n: Int) -> Int {
    let i = 0;
    while (i < n) {
        if (i == 5) { break; }
        i = i + 1;
    }
    return i;
}

func select(x: Int) -> Int {
    return match x { 1 => 40, _ => 42 };
}

func checkBranch(fn: IRNode) -> IRNode {
    let body = irBody(irFunction(fn));
    let branch = irIf(irStatement(body, 0));
    let cmp = irBinary(branch.condition);
    let neg = irUnary(irReturnValue(irStatement(branch.thenBranch, 0)));
    let sum = irBinary(irReturnValue(irStatement(irElse(branch), 0)));
    if (!branch.hasElseBranch || cmp.operation != "Less" || cmp.right.value != 0 ||
        neg.operation != "Negate" || !neg.operand.place.sameBinding(cmp.left.place) ||
        sum.operation != "Add" || sum.right.value != 2 || !irExpression(sum.right).isConstant) {
        return syntaxError("Unexpected IR branch operands");
    }
    return sum.right;
}

func checkLoop(fn: IRNode) -> IRNode {
    let body = irBody(irFunction(fn));
    let decl = irStatement(body, 0);
    let cycle = irLoop(irStatement(body, 1));
    let cmp = irBinary(irLoopCondition(cycle));
    let branch = irIf(irStatement(cycle.body, 0));
    let jump = irStatement(branch.thenBranch, 0);
    let update = irStatement(cycle.body, 1).expression;
    if (body.statementCount != 3 || body.cleanupCount != 0 || !decl.hasInitializer ||
        cycle.test != "While" || !cmp.left.place.sameBinding(decl) ||
        branch.hasElseBranch || !jump.sameBinding(cycle.node) || jump.cleanupCount != 0 ||
        !irExpression(update.target).writable || !update.target.sameBinding(decl) ||
        update.storedValue.right.value != 1) {
        return syntaxError("Unexpected IR loop structure");
    }
    return decl.initializer;
}

func checkCases(fn: IRNode) -> IRNode {
    let expr = irReturnValue(irStatement(irBody(irFunction(fn)), 0));
    let first = irCase(expr, 0);
    let fallback = irCase(expr, 1);
    if (expr.caseCount != 2 || first.isDefault || irPattern(first).value != 1 ||
        first.body.value != 40 || !fallback.isDefault || fallback.body.value != 42) {
        return syntaxError("Unexpected IR match arms");
    }
    return fallback.body;
}

func lookup() -> Int {
    let values = [40, 42];
    for (let i = 0; i < 2; i++) {
        if (i == 1) { return values[i]; }
    }
    return 0;
}

func checkArray(fn: IRNode) -> IRNode {
    let body = irBody(irFunction(fn));
    let array = irStatement(body, 0).initializer;
    let cycle = irLoop(irStatement(body, 1));
    let branch = irIf(irStatement(cycle.body, 0));
    let access = irReturnValue(irStatement(branch.thenBranch, 0)).place;
    if (array.elementCount != 2 || array.element(1).value != 42 ||
        cycle.node.init.initializer.value != 0 || cycle.node.step.operation != "Add" ||
        access.indexCount != 1 || !access.index(0).place.sameBinding(cycle.node.init)) {
        return syntaxError("Unexpected IR array access");
    }
    return array.element(0);
}

func main() -> Int {
    let item = checkArray(irOf(lookup));
    let addend = checkBranch(irOf(choose));
    let start = checkLoop(irOf(count));
    let result = checkCases(irOf(select));
    return result.value;
}
