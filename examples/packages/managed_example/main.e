import ownership;
import boxes;
func putchar(n: Int) -> Int;
func newline() -> Void { putchar(10); }
lifecycle @drop = onScopeExit(exclusive, 0);
lifecycle @copy = onBindingCopied(exclusive, 0);
lifecycle @move = onBindingMoved(exclusive, 0);
func extract(box: boxes.Box(Tag)) -> Int { return box.value.n; }
struct Tag { let n: Int; }
@drop func dropTag(tag: Tag) -> Void { putchar(tag.n); }
@move func moved(tag: Tag) -> Void { putchar(77); }
@copy func copied(tag: Tag) -> Void { putchar(67); }
func main() -> Int {
    defer newline();
    let x: boxes.Box(Tag) = boxes.Box(Tag(65));
    let y := x;
    x = Box(Tag)(Tag(66));
    let z = y;
    z := x;
    return y.value.n - 23;
}
