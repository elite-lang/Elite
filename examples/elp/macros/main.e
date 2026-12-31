import answer;

func printf(format: String, ...) -> Int;

func main() -> Int {
    let x = 16;
    let a = @calculate(x, 4);
    let b = @calculate(x, 5);
    printf("results = %d, %d\n", a, b);
    return 0;
}
