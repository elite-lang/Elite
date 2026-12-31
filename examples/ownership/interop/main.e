import counters;

func main() -> Int {
    let count = 40;
    counters.bump(count);
    return counters.read(count) + 1;
}
