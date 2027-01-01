import columns;

struct Reading {
    let start: Int;
    let valid: Bool;
    let stop: Int;
}

let Range = columns.integers(Reading, "tick_");

func duration(r: Range) -> Int {
    return r.tick_stop - r.tick_start;
}

func main() -> Int {
    return duration(Range(8, 50));
}
