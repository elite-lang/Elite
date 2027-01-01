import ownership;

func putchar(n: Int) -> Int;
func newline() -> Void { putchar(10); }
struct Tag { let n: Int; }
struct Box(T: Type) { let value: T; }

lifecycle @drop = onScopeExit(exclusive, 0);
lifecycle @copy = onBindingCopied(exclusive, 0);
lifecycle @move = onBindingMoved(exclusive, 0);
@drop func release(tag: Tag) -> Void { putchar(tag.n); }
@copy func retain(tag: Tag) -> Void { putchar(43); }
@move func transfer(tag: Tag) -> Void { putchar(62); }

func main() -> Int {
    defer newline();
    let slots = [Box(Tag(65)), Box(Tag(66))];
    let i = 0;
    slots[0].value = slots[0].value;
    slots[i++].value = Tag(67);
    let next = Tag(68);
    slots[i++].value := next;
    if (i != 2) { return 1; }
    return slots[0].value.n + slots[1].value.n - 93;
}
