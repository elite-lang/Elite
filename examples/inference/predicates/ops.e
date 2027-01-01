import inference;
import widths;

func twice(T: Type(widths.Word, Operator(Add)), value: T) -> T {
    return value + value;
}

func unbox(T: Type(widths.BoxedField(value, Int)), box: T) -> Int {
    return box.value;
}

func score(T: Type(AnyOf(AllOf(widths.Word, Not(Unsigned)), widths.BoxOf(AllOf(Signed, widths.Word)))), x: T) -> Int {
    return 1;
}
func score(T: Type, x: T) -> Int { return 0; }
