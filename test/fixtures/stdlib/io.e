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
    let chunks = openRead("text");
    if (chunks.readChunk(0).ok || chunks.readChunk(-1).eof) { return 15; }
    let head = chunks.readChunk(5);
    if (!head.ok || head.eof || head.text != "猫\r\n") { return 16; }
    let tail = chunks.readChunk(9000);
    if (!tail.ok || tail.text != "42" || !chunks.readChunk(1).eof) { return 17; }
    if (!chunks.close() || chunks.readChunk(1).ok || chunks.readChunk(1).eof) { return 18; }
    let binary = openRead("binary");
    let invalid = binary.readChunk(2);
    if (invalid.ok || invalid.eof) { return 19; }
    let buf = new UInt8[4];
    let raw = openRead("binary");
    if (raw.readInto(buf) != 2 || Int(buf[0]) != 0 || Int(buf[1]) != 255) { return 20; }
    if (raw.readInto(buf) != 0 || !raw.close() || raw.readInto(buf) != -1) { return 21; }
    let again = openRead("text");
    if (again.readInto(buf) != 4 || Int(buf[3]) != 13) { return 22; }
    if (again.readInto(buf) != 3 || Int(buf[0]) != 10 || Int(buf[2]) != 50) { return 23; }
    let writer = openWrite("out");
    if (writer.readInto(buf) != -1) { return 24; }
    delete[] buf;
    return 42;
}
