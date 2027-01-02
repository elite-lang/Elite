func find(n: Int) -> Int {
    let i = 0;
    while (i < n) {
        if (i == 3) { return 40; }
        i++;
    }
    return 0;
}

func main() -> Int {
    let fn = irNewFunction(Int);
    let arg = fn.parameter(Int);
    let found = fn.inline(find, arg);
    fn.ret(fn.binary("+", found, fn.constant(2)));
    let generated = functionOf(fn.build());
    if (generated(1) != 2) { return 0; }
    return generated(10);
}
