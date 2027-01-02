struct Pair { let a: Int; let b: Int; }
func makeSum(T: Type) -> Fn(T, Int) {
    let fn = irNewFunction(Int);
    let x = fn.parameter(T);
    let sum = fn.local(fn.constant(0));
    for (field in fields(T)) {
        let term = fn.getField(x, field.name);
        fn.store(sum, fn.binary("+", sum, term));
    }
    fn.ret(sum);
    return functionOf(fn.build());
}
func main() -> Int {
    let sum = makeSum(Pair);
    return sum(Pair(20, 22));
}
