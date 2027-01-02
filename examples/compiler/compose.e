func double(x: Int) -> Int { return x + x; }
func increment(x: Int) -> Int { return x + 1; }

func main() -> Int {
    let fn = irNewFunction(Int);
    let x = fn.parameter(Int);
    let y = fn.inline(double, x);
    let z = fn.call(increment, y);
    let answer = fn.binary("+", z, fn.constant(1));
    fn.ret(answer);
    let composed = functionOf(fn.build());
    return composed(20);
}
