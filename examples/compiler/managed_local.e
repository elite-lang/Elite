func putchar(n: Int) -> Int;
func mark(n: Int) -> Void { putchar(n); }

struct Tag { let n: Int; }
lifecycle @drop = onScopeExit(exclusive, 0);
@drop func release(tag: Tag) -> Void { mark(tag.n); }

func make(n: Int) -> Tag { return Tag(n); }

func main() -> Int {
    defer mark(10);
    let fn = irNewFunction(Tag);
    let first = fn.local(fn.call(make, fn.constant(65)));
    let result = fn.local(fn.call(make, fn.constant(66)));
    let last = fn.local(fn.call(make, fn.constant(67)));
    fn.ret(result);
    let generated = functionOf(fn.build());
    let tag = generated();
    mark(68);
    return tag.n - 24;
}
