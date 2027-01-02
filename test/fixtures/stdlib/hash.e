import std.hash;
struct Key { let id: Int; }
func hashKey(k: Key) -> Int { return -7; }
func keysEqual(a: Key, b: Key) -> Bool { return a.id == b.id; }
specialize Index = std.HashMap(Key, Int);
specialize Seen = std.HashSet(Int);
specialize Groups = std.HashMap(String, Seen);

func copySeen(s: Seen) -> Seen { return s.clone(); }
func plusKey(n: Int) -> Int { return n + 1; }
func main() -> Int {
    if (hashKey("") != 0 || hashKey("猫") != 3982702) { return 30; }
    let m = makeIndex();
    if (m.reserve(-1) || !m.reserve(11)) { return 1; }
    for (let i = 0; i < 200; i++) {
        if (!m.put(Key(i), i)) { return 2; }
    }
    if (m.size() != 200 || m.capacity() < 200) { return 3; }
    let alias = m;
    alias.put(Key(7), 42);
    let copy = m.clone();
    if (!m.erase(Key(199)) || !m.erase(Key(0)) || m.erase(Key(0))) { return 4; }
    for (let i = 2; i < 199; i = i + 2) {
        if (!m.erase(Key(i))) { return 5; }
    }
    if (alias.size() != 99 || copy.size() != 200) { return 6; }
    for (let i = 1; i < 199; i++) {
        if (m.contains(Key(i)) != (i % 2 == 1)) { return 7; }
    }
    if (m.getOr(Key(7), 0) != 42 || m.getOr(Key(0), -1) != -1) { return 8; }
    let found = false;
    for (let i = 0; i < m.size(); i++) {
        if (m.keyOr(i, Key(-1)).id == 7 && m.valueOr(i, -1) == 42) { found = true; }
    }
    if (!found || m.valueOr(-1, 0) != 0 || m.valueOr(m.size(), 0) != 0) { return 14; }
    let order = makeIndex();
    order.put(Key(1), 1);
    order.put(Key(2), 2);
    order.put(Key(3), 3);
    if (!order.erase(Key(2)) || order.keyOr(0, Key(-1)).id != 1 || order.keyOr(1, Key(-1)).id != 3) { return 15; }
    m.clear();
    if (alias.size() != 0 || !m.put(Key(0), 1)) { return 9; }

    let s = makeSeen();
    if (!s.add(-1) || s.add(-1) || !s.add(7) || !s.add(2)) { return 10; }
    if (!s.erase(-1) || !s.contains(2) || !s.contains(7)) { return 11; }
    let seenCopy = s.cloneWith(plusKey);
    if (!seenCopy.contains(3) || seenCopy.contains(2) || s.contains(3)) { return 16; }
    let otherSeen = makeSeen();
    otherSeen.add(7);
    otherSeen.add(9);
    let both = s.unionWith(otherSeen);
    if (!both.contains(2) || !both.contains(9) || s.intersectWith(otherSeen).size() != 1) { return 17; }
    let groups = makeGroups();
    groups.put("猫", s);
    groups.put("", s);
    let snap = groups.clone();
    let deep = groups.cloneWith(copySeen);
    s.add(123);
    let empty = makeSeen();
    groups.put("猫", empty);
    groups.clear();
    let members = snap.getOr("猫", empty);
    if (!members.contains(2) || !snap.contains("")) { return 12; }
    let independent = deep.getOr("猫", empty);
    if (!members.contains(123) || independent.contains(123)) { return 13; }
    return copy.getOr(Key(7), 0);
}
