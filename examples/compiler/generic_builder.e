func identity(T: Type, x: T) -> T { return x; }

func main() -> Int {
    let fn = irNewFunction(Int);
    let x = fn.parameter(Int);
    fn.ret(fn.inline(identity, fn.call(identity, x)));
    let generated = functionOf(fn.build());
    return generated(42);
}
