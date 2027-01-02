// A concrete type and a filtered family share one candidate domain.
func keep(x: T) -> T where T in Bool | (Integer & ~Unsigned) {
    return x;
}

func main() -> Int {
    if (keep(true)) { return keep(42); }
    return 1;
}
