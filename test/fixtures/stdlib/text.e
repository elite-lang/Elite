import std.strings;

func token(text: String) -> StringView {
    let whole = view(text);
    let begin = whole.find(":");
    let part = whole.subview(begin + 1, whole.size());
    return part.trim();
}

func main() -> Int {
    let name = token("node:  猫.a.e  ");
    if (!name.ok || name.size() != 7 || name.byteAt(0) != 231 || name.byteAt(7) != -1) { return 1; }
    if (name.find(".") != 3 || name.find(".", 4) != 5 || name.find("x") != -1) { return 2; }
    if (!name.startsWith("猫") || !name.endsWith(".e") || name.find("", 7) != 7) { return 3; }
    let empty = name.subview(7, 7);
    if (!empty.ok || empty.size() != 0 || empty.toString() != "") { return 4; }
    let bad = name.subview(4, 3);
    if (bad.ok || bad.byteAt(0) != -1 || name.subview(-1, 2).ok || name.subview(3, 8).ok) { return 5; }
    let b = stringBuilder();
    if (b.toString() != "" || b.reserve(-1) || !b.appendByte(0) || b.toString() != "" || b.appendByte(256) || b.append(bad)) { return 6; }
    b.clear();
    if (!b.append("name=") || !b.append(name) || !b.appendByte(10)) { return 7; }
    let saved = b.toString();
    let alias = b;
    let independent = b.clone();
    for (let i = 0; i < 1000; i++) { alias.append("abcd"); }
    if (b.size() != 4013 || b.capacity() < b.size() || independent.size() != 13) { return 8; }
    let cap = b.capacity();
    b.clear();
    if (alias.size() != 0 || alias.capacity() != cap || saved != "name=猫.a.e\n") { return 9; }
    if (independent.toString() != saved || !b.append(view("again")) || b.toString() != "again") { return 10; }
    let input = view("id:-2147483648;");
    let n = parseInt(input.subview(3, 14));
    if (!n.ok || parseInt(bad).ok) { return 11; }
    b.clear();
    if (!b.appendInt(n.value) || !b.appendInt(0) || !b.appendInt(42)) { return 12; }
    if (b.toString() != "-2147483648042") { return 13; }
    return 42;
}
