import std;

func main() -> Int {
    if (gcd(-84, 126) != Int64(42) || gcd(0, 0) != Int64(0)) { return 1; }
    if (min(-1, 2) != -1 || max(8, 3) != 8 || clamp(14, 0, 10) != 10) { return 2; }
    if (!startsWith("猫abc", "猫") || !endsWith("猫abc", "abc") || startsWith("a", "aa")) { return 3; }
    if (trim(" \t\r\n") != "" || trim(" Elite ") != "Elite") { return 4; }
    let n = parseInt("-2147483648");
    if (!n.ok || toString(n.value) != "-2147483648" || abs(n.value) != Int64(2147483647) + Int64(1)) { return 5; }
    if (parseInt("2147483648").ok || parseInt("-2147483649").ok || parseInt("42!").ok) { return 6; }
    if (parseInt("").ok || parseInt("-").ok || parseInt("+42").value != 42) { return 7; }
    let v = vector();
    v.push(42);
    return v.pop().value;
}
