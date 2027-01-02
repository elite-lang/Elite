import std.strings;

struct Token { let text: String; }

func first(T: Type, a: T, b: T) -> T { return a; }
func forward(T: Type, a: T, b: T) -> T { return first(T, a, b); }

func capture(s: String) -> Fn(Int, String) { return (i: Int) => s + toString(i); }

func main() -> Int {
    if (sizeOf(String) != 16) { return 4; }
    let a = "1234567890123";
    let short = a + "4";
    let long = short + "5";
    let borrowed = view(short)[1:];
    let temporary = view(a + "4")[2:];
    let shared = long;
    long = "";
    if (len(short) != 14 || len(shared) != 15 || shared != "123456789012345") { return 5; }
    if (temporary.toString() != "345678901234" || borrowed.toString() != "2345678901234") { return 6; }
    short = "";
    if (len(short) != 0 || parseInt(view("4" + "2")).value != 42) { return 7; }
    let s = "";
    // Keeping all distinct prefixes would require more than 120 MiB.
    for (let i = 0; i < 16000; i++) { s = s + "a"; }
    let suffix = view(s)[100:];
    if (suffix.size() != 15900 || suffix.byteAt(400) != 97) { return 1; }

    if (suffix[15898:].toString() != "aa") { return 8; }
    s = "changed";
    let saved = capture(s + "-");
    if (saved(42) != "changed-42") { return 3; }
    let pick: Fn(String, String, String) = first(String);
    let words = std.Vector(String)();
    words.push(pick(s + "!", s + "?"));
    let token = forward(Token, Token(words.getOr(0, "")), Token(s + "."));
    words.clear();
    for (let i = 0; i < 100; i++) { words.push(s + "?"); }
    if (token.text != "changed!") { return 2; }
    return 42;
}
