func putchar(n: Int) -> Int;
func mark(n: Int) -> Void { putchar(n); }

struct Tag { let n: Int; }
lifecycle @drop = onScopeExit(exclusive, 0);
@drop func release(tag: Tag) -> Void { mark(tag.n); }

func make(n: Int) -> Tag { return Tag(n); }
func choose(a: Tag, b: Tag) -> Tag {
    let answer = Tag(70);
    defer mark(68);
    if (a.n == 65) {
        let inner = Tag(67);
        return answer;
    }
    return Tag(71);
}

func main() -> Int {
    defer mark(10);
    let fn = irNewFunction(Tag);
    fn.emit(fn.inline(make, fn.constant(88)));
    let a = fn.call(make, fn.constant(65));
    let b = fn.call(make, fn.constant(66));
    fn.ret(fn.inline(choose, a, b));
    let generated = functionOf(fn.build());
    let result = generated();
    mark(69);
    return result.n - 28;
}
