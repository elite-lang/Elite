func putchar(code: Int) -> Int;
struct Guard { let code: Int; }
lifecycle @copyGuard = onBindingCopied(exclusive, 0);
lifecycle @dropGuard = onScopeExit(exclusive, 0);
@copyGuard func retain(g: Guard) -> Void { putchar(67); }
@dropGuard func release(g: Guard) -> Void { putchar(g.code); }
func begin() -> Guard { let g = Guard(68); return g; }
func main() -> Int {
    let a = begin();
    putchar(65);
    { let b = a; putchar(66); }
    putchar(69);
    return 0;
}
