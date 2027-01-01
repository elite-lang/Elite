import ownership;
func putchar(n: Int) -> Int;
func newline() -> Void { putchar(10); }
struct Buffer { let p: *Int; }
struct Slot { let item: Buffer; }
lifecycle @drop = onScopeExit(exclusive, 0);
lifecycle @move = onBindingMoved(exclusive, 0);
@move func transfer(b: Buffer) -> Void { putchar(62); }
@drop func release(b: Buffer) -> Void {
    putchar(*b.p);
    delete b.p;
}
func main() -> Int {
    defer newline();
    let slots = [Slot(Buffer(new Int(65))), Slot(Buffer(new Int(66)))];
    let i = 0;
    let old = replace(slots[i++].item, Buffer(new Int(67)));
    if (i != 1 || *old.p != 65 || *slots[0].item.p != 67) { return 1; }
    replace(slots[0].item, Buffer(new Int(68)));
    return *old.p + *slots[0].item.p - 91;
}
