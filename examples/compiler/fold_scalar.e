import library.compiler.ir;

func scale(x: UInt16, factor: Float32) -> Float64 {
    let product = Float32(x) * factor;
    return Float64(product);
}

func parseValue() -> Float64 {
    let text = "IR" + "42";
    let digits = text[2:];
    let tens = UInt16(digits[0]) - UInt16(48);
    let ones = UInt16(digits[1]) - UInt16(48);
    return scale(tens, Float32(10)) + Float64(ones);
}

func compute() -> Float64 { return parseValue(); }

func main() -> Int {
    let fn = irFunction(irOf(compute));
    let folded = foldIRScalar(irReturnValue(irBody(fn)[0]));
    return Int(folded.value);
}
