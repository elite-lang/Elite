import dataflow;

func choose(flag: Bool) -> Int {
    let x: Int;
    if (flag) { x = 42; } else { x = 7; }
    return x;
}

func main() -> Int {
    return choose(true);
}
