import std.bitset;
specialize Pending = std.Deque(Int);
specialize Codes = std.Vector(Int);

func ascending(a: Int, b: Int) -> Bool { return a < b; }

func main() -> Int {
    let seen = bitSet(256);
    let pending = makePending();
    let codes = makeCodes();
    pending.pushBack(42);
    pending.pushFront(65);
    pending.pushBack(42);
    while (pending.size() > 0) {
        let code = pending.frontOr(-1);
        pending.popFront();
        if (seen.add(code)) { codes.push(code); }
    }
    codes.sortBy(ascending);
    if (seen.count() != 2) { return 1; }
    return codes.getOr(0, -1);
}
