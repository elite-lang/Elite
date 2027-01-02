import std.strings;

func token(text: String) -> String {
    let whole = view(text);
    let begin = whole.find(":");
    return trim(whole[begin + 1:]);
}

func extended(input: std.Vector(UInt8)) -> std.Vector(UInt8) {
    let copy = input;
    copy.append("!");
    return copy;
}

func main() -> Int {
    let name = view(token("node:  猫.a.e  "));
    if (len(name) != 7 || name.byteAt(0) != 231 || name.byteAt(7) != -1) { return 1; }
    if (name.find(".") != 3 || name.find(".", 4) != 5 || name.find("x") != -1) { return 2; }
    if (!name.startsWith("猫") || !name.endsWith(".e") || name.find("", 7) != 7) { return 3; }
    let empty = name[7:7];
    if (len(empty) != 0 || empty.toString() != "" || parseInt(empty).ok) { return 4; }
    if (name[3:][1:2].toString() != "a" || name.byteAt(-1) != -1) { return 5; }

    let b = std.Vector(UInt8)();
    if (b.toString() != "" || b.reserve(-1) || b.appendByte(0) || b.appendByte(256)) { return 6; }
    if (!b.append("name=") || !b.append(name) || !b.appendByte(10)) { return 7; }
    let saved = b.toString();
    let independent = b;
    for (let i = 0; i < 1000; i++) { b.append("abcd"); }
    if (b.size() != 4013 || b.capacity() < b.size() || independent.size() != 13) { return 8; }
    let cap = b.capacity();
    b.clear();
    if (b.size() != 0 || b.capacity() != cap || saved != "name=猫.a.e\n") { return 9; }
    if (independent.toString() != saved || !b.append(view("again"))) { return 10; }
    let input = view("id:-2147483648;");
    let n = parseInt(input[3:14]);
    if (!n.ok || parseInt(input[3:15]).ok) { return 11; }
    b.clear();
    if (!b.appendInt(n.value) || !b.appendInt(0) || !b.appendInt(42)) { return 12; }
    if (b.toString() != "-2147483648042") { return 13; }

    let s = std.Vector(UInt8)();
    if (!s.append("猫") || !s.append(view("abc")[1:3])) { return 14; }
    let copy = s;
    if (!s.set(3, UInt8(65)) || copy.toString() != "猫bc" || s.toString() != "猫Ac") { return 15; }
    let more = extended(copy);
    if (more.toString() != "猫bc!" || copy.size() != 5) { return 16; }
    if (!s.append(s) || s.toString() != "猫Ac猫Ac") { return 17; }
    if (!s.push(UInt8(0)) || s.toString() != "") { return 18; }
    s.clear();
    for (let i = 0; i < 16000; i++) { s.appendByte(97); }
    if (s.size() != 16000 || len(s.toString()) != 16000) { return 19; }
    return 42;
}
