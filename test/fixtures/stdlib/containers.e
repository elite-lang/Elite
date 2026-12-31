import std.vector;
import std.map;

func make() -> IntVector {
    let v = vector();
    for (let i = 0; i < 65; i++) { v.push(64 - i); }
    return v;
}

func main() -> Int {
    let v = make();
    let alias = v;
    let snapshot = v.clone();
    if (v.size() != 65 || v.capacity() < 65) { return 1; }
    if (!alias.reserve(150) || v.capacity() != 150 || alias.reserve(-1)) { return 2; }
    v.sort();
    if (v.at(0).value != 0 || alias.at(64).value != 64) { return 3; }
    if (!v.insert(1, -42) || alias.removeAt(1).value != -42 || v.at(1).value != 1) { return 4; }
    if (v.at(-1).ok || alias.at(65).ok || v.set(65, 1) || v.insert(66, 1)) { return 5; }
    if (!alias.set(64, 42) || v.pop().value != 42) { return 6; }
    v = vector();
    if (v.pop().ok || alias.size() != 64) { return 7; }
    alias.clear();
    if (snapshot.size() != 65 || snapshot.at(0).value != 64) { return 14; }
    if (alias.size() != 0 || alias.capacity() != 150) { return 8; }

    let m = stringMap();
    if (m.get("missing").ok || m.erase("missing")) { return 9; }
    if (!m.put("a", 0) || !m.get("a").ok || m.put("a", 4)) { return 10; }
    let other = m;
    other.put("猫", 5);
    m.put("c", 6);
    if (!m.contains("猫") || m.count() != 3 || other.get("a").value != 4) { return 11; }
    if (!m.erase("猫") || !m.erase("c") || other.count() != 1) { return 12; }
    let saved = m.clone();
    other.clearMap();
    if (saved.get("a").value != 4) { return 15; }
    if (m.count() != 0 || !m.put("again", 42)) { return 13; }
    return other.get("again").value;
}
