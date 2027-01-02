import std.vector;
struct Token { let kind: String; let offset: Int; }
specialize Tokens = std.Vector(Token);
specialize Words = std.Vector(String);
specialize Positions = std.Set(Int);
specialize Symbols = std.Map(String, Int);

func build() -> Tokens {
    let v = makeTokens();
    for (let i = 0; i < 65; i++) { v.push(Token("id", i)); }
    return v;
}

func main() -> Int {
    let v = build();
    let alias = v;
    let copy = v.clone();
    let fallback = Token("", -1);
    if (!alias.set(0, Token("start", 42)) || copy.getOr(0, fallback).offset != 0) { return 1; }
    if (alias.getOr(0, fallback).offset != 42 || v.getOr(0, fallback).offset != 0 || !v.insert(1, Token("new", 12))) { return 2; }
    if (!v.removeAt(1) || v.getOr(1, fallback).offset != 1 || v.removeAt(-1)) { return 3; }
    if (v.size() != 65 || v.getOr(65, fallback).offset != -1) { return 4; }
    let words = makeWords();
    words.push("Elite");
    if (words.getOr(0, "") != "Elite" || words.reserve(-1)) { return 5; }
    let set = makePositions();
    if (!set.add(5) || set.add(5) || !set.add(-1) || !set.add(2)) { return 6; }
    if (set.getOr(0, 0) != -1 || set.getOr(1, 0) != 2 || !set.erase(2) || set.contains(2)) { return 7; }
    let m = makeSymbols();
    m.put("z", 3);
    m.put("a", 1);
    m.put("z", 42);
    if (m.size() != 2 || m.keyOr(0, "") != "a" || m.getOr("b", -1) != -1) { return 8; }
    if (m.valueOr(0, -1) != 1 || m.valueOr(1, -1) != 42 || m.valueOr(2, -1) != -1) { return 11; }
    let saved = m.clone();
    if (!m.erase("z") || m.erase("z") || m.contains("z")) { return 9; }
    let legacy = vector();
    legacy.push(9);
    if (legacy.size() != 1) { return 10; }
    return saved.getOr("z", 0);
}
