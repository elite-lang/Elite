import library.compiler.ir;

func check(n: Int) -> Void {
    if (n < 0) { return; }
    let values = [40, 42];
    let value = values[n];
}

func main() -> Int {
    let reflected = functionOf(irFunction(irOf(check)));
    reflected(0);
    let fn = irNewFunction(Void);
    let n = fn.parameter(Int);
    fn.emit(fn.inline(check, n));
    fn.emit(fn.call(check, n));
    fn.ret();
    let run = functionOf(fn.build());
    let i = -1;
    run(i++);
    run(i++);
    run(i++);
    return i + 40;
}
