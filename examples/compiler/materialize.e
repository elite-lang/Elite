import library.compiler.ir;

func increment(n: Int) -> Int { return n + 1; }
func compute() -> Int { return increment(40); }

func main() -> Int {
    let fn = irFunction(irOf(compute));
    let call = irCall(irReturnValue(irBody(fn)[0]));
    let updated = replaceIR(fn, irArgument(call, 0), irConstant(41));
    let generated = functionOf(updated);
    let other = functionOf(replaceIR(fn, irArgument(call, 0), irConstant(39)));
    if (irOf(generated).sameBinding(irOf(other)) || other() != 40) { return 0; }
    if (irOf(generated).sameBinding(fn.node)) { return 0; }
    if (compute() != 41) { return 0; }
    return generated();
}
