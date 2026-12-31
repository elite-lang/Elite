import std.hash;

specialize Counts = std.HashMap(String, Int);
specialize Names = std.HashSet(String);

func record(counts: Counts, names: Names, name: String) -> Void {
    names.add(name);
    counts.put(name, counts.getOr(name, 0) + 1);
}

func main() -> Int {
    let counts = makeCounts();
    let names = makeNames();
    record(counts, names, "Expr");
    record(counts, names, "Stmt");
    record(counts, names, "Expr");
    if (names.size() == 2 && counts.getOr("Expr", 0) == 2) { return 42; }
    return 1;
}
