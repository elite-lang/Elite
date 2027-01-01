import inference;
import widths;

func twice(T: Type(widths.Word, Operator(Add)), value: T) -> T {
    return value + value;
}

func unbox(T: Type(widths.BoxedWord), box: T) -> Int {
    return box.value;
}
