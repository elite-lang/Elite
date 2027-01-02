func multiply(n: Int) -> Fn(Int, Int) {
    return (x: Int) => n * x;
}

func main() -> Int {
    let twice = eval(multiply(2));
    let triple = $(multiply(3));
    return twice(6) + triple(10);
}
