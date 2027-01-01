import ownership;
func putchar(n: Int) -> Int;
func newline() -> Void { putchar(10); }
struct Buffer { let p: *Int; }
lifecycle @drop = onScopeExit(exclusive, 0);
@drop func release(b: Buffer) -> Void {
    putchar(*b.p);
    delete b.p;
}
func main() -> Int {
    defer newline();
    let a = [Buffer(new Int(65)), Buffer(new Int(66))];
    let next = Buffer(new Int(67));
    a[0] := next;
    next = Buffer(new Int(68));
    a[1] = Buffer(new Int(69));
    return *a[0].p - 25;
}
