struct Guard { let n: Int; }
lifecycle @drop = onScopeExit(exclusive, 0);
@drop func release(g: Guard) -> Void {
    let check = 1 / g.n;
}
func verify(n: Int) -> Void { let check = 1 / n; }
func work(n: Int) -> Int {
    let g = Guard(n);
    defer verify(n);
    if (n > 0) { return n + 1; }
    return 0;
}
func main() -> Int { return $(work(41)); }
