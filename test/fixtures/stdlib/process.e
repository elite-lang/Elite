import std.process;
import std.io;

func main() -> Int {
    if (argument(-1).ok || argument(argCount()).ok) { return 1; }
    if (argCount() == 0) { return 42; }
    if (argCount() != 4 || argument(0).text != "a b") { return 2; }
    if (!argument(1).ok || argument(1).text != "") { return 3; }
    if (argument(2).text != "--check" || argument(3).text != "猫") { return 4; }
    if (!eprint("error ") || !eprintln(argument(0).text)) { return 5; }
    if (!println(argument(3).text)) { return 6; }
    return 42;
}
