@comptime func offset(n: Int) -> Fn(Int, Int) {
    let delta = n + 1;
    return (x: Int) => x + delta;
}

func apply(x: Int) -> Int {
    let first = $(offset(1));
    let second = $(offset(2));
    return second(first(x));
}

func main() -> Int { return apply(37); }
