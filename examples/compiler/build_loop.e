func main() -> Int {
    let fn = irNewFunction(Int);
    let n = fn.parameter(Int);
    let i = fn.local(fn.constant(0));
    let total = fn.local(fn.constant(0));
    fn.loop(fn.binary("<", i, n));
        fn.store(total, fn.binary("+", total, i));
        fn.store(i, fn.binary("+", i, fn.constant(1)));
    fn.end();
    fn.branch(fn.binary("==", total, fn.constant(36)));
        fn.store(total, fn.binary("+", total, fn.constant(6)));
    fn.end();
    fn.ret(total);
    let sum = functionOf(fn.build());
    return sum(9);
}
