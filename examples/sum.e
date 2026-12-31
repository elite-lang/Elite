func sum(n: Int) -> Int {
    let total = 0;
    let i = 1;
    while (i <= n) {
        total = total + i;
        i = i + 1;
    }
    return total;
}

func main() -> Int {
    return sum(6) * 2;
}
