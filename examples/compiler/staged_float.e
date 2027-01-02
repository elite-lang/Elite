func scale(n: Int) -> Int {
    let x = Float32(n);
    return Int(Float(x) * 1.5);
}

func main() -> Int {
    let fn = irNewFunction(Int);
    let x = fn.parameter(Int);
    fn.ret(fn.convert(fn.convert(x, Float32), Int));
    let work = functionOf(fn.build());
    return work($(scale(28)));
}
