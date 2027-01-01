import compiler.ir;
func allowed(flag: Bool, x: Int) -> Bool {
    let ok = flag;
    ok = ok && x > 0;
    return ok;
}
func scalar(x: Int) -> Int {
    let y = x;
    let base = if (allowed(true, x)) { let old = y++; old + y } else { 1 / (x - 20) };
    return base + 1;
}
func work(x: Int) -> Int {
    let y = x;
    { defer y = y * 2; defer y = y + 1; }
    defer y = 0;
    return y;
}
func jumps() -> Int {
    let n = 0;
    while (n < 3) {
        defer n = n + 1;
        if (n == 0) { continue; }
        break;
    }
    return n;
}
func invoke() -> Int { return scalar(20) + work(20) - 40 - jumps(); }
func main() -> Int {
    let fn = irFunction(irOf(invoke));
    let result = foldIRInt(irReturnValue(irStatement(irBody(fn), 0)));
    return result.value;
}
