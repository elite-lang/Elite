import std.memory;
specialize Numbers = std.Arena(Int);
specialize Words = std.Arena(String);

func expired() -> ArenaId {
    let local = makeNumbers();
    return local.create(1);
}

func main() -> Int {
    let a = makeNumbers();
    let b = makeNumbers();
    let words = makeWords();
    let old = expired();
    let first = a.create(7);
    let alias = a;
    let other = b.create(8);
    let word = words.create("hello");
    if (a.contains(old) || a.contains(other) || a.contains(word)) { return 1; }
    if (a.contains(invalidArenaId()) || a.contains(ArenaId(first.epoch, 1))) { return 2; }
    if (words.getOr(word, "") != "hello") { return 3; }
    for (let i = 1; i < 3000; i++) {
        let id = alias.create(i);
        if (a.getOr(id, -1) != i) { return 4; }
    }
    if (alias.getOr(first, -1) != 7) { return 9; }
    if (a.getOr(ArenaId(first.epoch, 1023), -1) != 1023) { return 10; }
    if (a.size() != 3000 || !alias.set(first, 42) || a.getOr(first, -1) != 42) { return 5; }
    if (a.getOr(other, -1) != -1 || b.set(first, 0)) { return 6; }
    alias.reset();
    if (a.size() != 0 || a.contains(first)) { return 7; }
    let fresh = a.create(42);
    if (alias.set(first, 0) || a.getOr(first, -1) != -1) { return 8; }
    b.reset();
    b.reset();
    return alias.getOr(fresh, -1);
}
