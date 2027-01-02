import library.compiler.ir;

func increment(n: Int) -> Int { return n + 1; }
func compute() -> Int { return increment(40); }

func main() -> Int {
    let fn = irFunction(irOf(compute));
    let target = irFunction(irOf(increment));
    let body = irBody(fn);
    let call = irCall(irReturnValue(body[0]));
    let original = irArgument(call, 0);
    let updated = replaceIR(fn, original, irConstant(41));
    let copy = irBody(updated);
    let revised = irArgument(irCall(irReturnValue(copy[0])), 0);

    if (call.node.sameBinding(target.node) &&
        sameType(call.result, Int) &&
        sameType(irParameter(target, 0).valueType, original.type) &&
        original.value == 40 && revised.value == 41) {
        return compute() + revised.value - original.value;
    }
    return 0;
}
