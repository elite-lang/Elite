import ownership;
import std.strings;

func number(bytes: Slice(UInt8)) -> Int {
    let part = bytes[1:3];
    return parseInt(part).value;
}

func main() -> Int {
    let bytes = view("x42y");
    let sub = bytes[0:3];
    return number(sub);
}
