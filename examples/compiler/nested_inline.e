func twice(n: Int) -> Int { return n + n; }

func main() -> Int {
    let inner = irNewFunction(Int);
    inner.ret(inner.inline(twice, inner.parameter(Int)));
    let double = functionOf(inner.build());

    let outer = irNewFunction(Int);
    let x = outer.parameter(Int);
    outer.ret(outer.binary("+", outer.inline(double, x), outer.inline(double, outer.constant(1))));
    let generated = functionOf(outer.build());
    return generated(20);
}
