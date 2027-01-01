import std.time;

func main() -> Int {
    let seconds = unixSeconds();
    let millis = unixMillis();
    if (seconds <= Int64(0) || millis < seconds * Int64(1000)) { return 1; }
    if (millis / Int64(1000) < seconds) { return 2; }
    let start = monotonicMillis();
    let later = monotonicMillis();
    if (later < start) { return 3; }
    return 42;
}
