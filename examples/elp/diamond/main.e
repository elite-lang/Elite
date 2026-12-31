import answer;

func printf(format: String, ...) -> Int;

func main() -> Int {
    let value = answer.calculate(20);
    printf("result = %d\n", value);
    return value;
}
