func increment(x: Int) -> Int { return x + 1; }
func main() -> Int {
    let first = functionOf(irOf(increment));
    let second = functionOf(irOf(increment));
    if (!irOf(first).sameBinding(irOf(second))) { return 0; }
    return second(first(40));
}
