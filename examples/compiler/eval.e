import library.compiler.evaluator;

func sum(n: Int) -> Int {
    let total = 0;
    let i = 1;
    while (i <= n) {
        total += i;
        i++;
    }
    return total;
}

func main() -> Int {
    return eval(sum(8) + sum(3));
}
