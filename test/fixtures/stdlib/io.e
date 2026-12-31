import std.io;
import std.strings;

func main() -> Int {
    let first = readLine();
    let empty = readLine();
    let last = readLine();
    let end = readLine();
    if (!first.ok || first.text != "Elite" || !empty.ok || empty.text != "") { return 1; }
    if (!last.ok || last.text != "42" || !end.eof || end.ok) { return 2; }
    if (!print(first.text) || !println(last.text)) { return 3; }
    if (readFile("missing/file").ok || writeFile("missing/file", "x")) { return 4; }
    if (!writeFile("text", "") || !readFile("text").ok) { return 5; }
    if (!writeFile("text", "猫\r\n") || !appendFile("text", last.text)) { return 6; }
    let contents = readFile("text");
    if (!contents.ok || contents.text != "猫\r\n42") { return 7; }
    let f = openRead("text");
    let alias = f;
    if (!f.isOpen() || f.write("bad") || f.nextLine().text != "猫") { return 8; }
    if (alias.nextLine().text != "42" || !f.nextLine().eof) { return 9; }
    if (!alias.close() || f.isOpen() || f.close() || f.nextLine().ok) { return 10; }
    {
        let out = openWrite("binary");
        if (out.writeByte(-1) || out.writeByte(256) || out.readByte() != -2) { return 11; }
        if (!out.writeByte(0) || !out.writeByte(255) || !out.flush()) { return 12; }
    }
    if (readFile("binary").ok) { return 13; }
    let source = openRead("binary");
    if (source.readByte() != 0 || source.readByte() != 255 || source.readByte() != -1) { return 14; }
    return 42;
}
