specialize LineStarts = std.Vector(Int);

func main() -> Int {
    let starts = makeLineStarts();
    if (!starts.push(0)) { return 1; }
    return starts.size();
}
