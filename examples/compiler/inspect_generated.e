import library.compiler.ir;

func main() -> Int {
    let builder = irNewFunction(Int);
    let x = builder.parameter(Int);
    builder.ret(builder.binary("+", x, builder.constant(2)));

    let fn = irFunction(builder.build());
    let add = irBinary(irReturnValue(irBody(fn)[0]));
    let generated = functionOf(fn);
    if (fn.parameterCount == 1 && sameType(irParameter(fn, 0).valueType, Int)) {
        return generated(38) + add.right.value;
    }
    return 0;
}
