import std.strings;
import std.utf8;

func main() -> Int {
    if (!isDigit(48) || isDigit(47) || !isAlpha(65) || !isAlpha(122) || isAlpha(48)) { return 1; }
    if (!isAlnum(57) || isAlnum(95) || !isSpace(32) || !isSpace(9) || isSpace(65)) { return 2; }
    if (hexDigit(70) != 15 || hexDigit(102) != 15 || hexDigit(71) != -1) { return 3; }
    if (!isHexDigit(97) || isHexDigit(103) || !isIdentStart(95) || isIdentStart(48)) { return 4; }
    if (!isIdentContinue(48) || isIdentContinue(45) || !isIdentContinue(122)) { return 5; }

    if (!contains("Elite language", "lang") || contains("Elite", "xyz") || !contains("", "")) { return 6; }
    if (find("ababa", "ba") != 1 || rfind("ababa", "ba") != 3 || rfind("ababa", "ba", 2) != 1) { return 7; }
    if (rfind("abc", "") != 3 || find("abc", "z") != -1 || rfind("abc", "z") != -1) { return 8; }
    let viewText = view("one,two,two");
    if (!viewText.contains("two") || viewText.rfind("two") != 8 || viewText.find("two") != 4) { return 9; }

    if (compare("abc", "abc") != 0 || compare("abc", "abd") >= 0 || compare("abd", "abc") <= 0) { return 10; }
    if (compare("ab", "abc") >= 0 || compare(view("猫"), "猫") != 0) { return 11; }
    if (compare(view("a"), view("b")) >= 0) { return 12; }

    let parts = split("a,b,,c", ",");
    if (parts.size() != 4 || parts.getOr(0, "") != "a" || parts.getOr(2, "x") != "") { return 13; }
    if (join(parts, ",") != "a,b,,c") { return 14; }
    let emptyParts = split("", ",");
    if (join(emptyParts, "-") != "") { return 14; }
    if (split("abc", "").size() != 1 || split("abc", "x").getOr(0, "") != "abc") { return 15; }
    if (replace("ababa", "ba", "X") != "aXX" || replace("abc", "", "x") != "abc") { return 16; }
    if (replace("aaa", "a", "aa") != "aaaaaa") { return 17; }

    if (escape("a\"b\\c\n") != "a\\\"b\\\\c\\n") { return 18; }
    let decoded = unescape("a\\\"b\\\\c\\n\\x41");
    if (!decoded.ok || decoded.value != "a\"b\\c\nA") { return 19; }
    if (unescape("\\").ok || unescape("\\x00").ok || unescape("\\q").position != 0) { return 20; }

    if (toString(Int64(-9223372036854775807) - Int64(1)) != "-9223372036854775808") { return 21; }
    if (toString(UInt64(18446744073709551615)) != "18446744073709551615") { return 22; }
    if (toString(true) != "true" || toString(false) != "false") { return 23; }
    let wide = std.Vector(UInt8)();
    if (!wide.appendInt64(Int64(-42)) || wide.toString() != "-42") { return 24; }

    let min64 = parseInt64("-9223372036854775808");
    if (!min64.ok || toString(min64.value) != "-9223372036854775808") { return 25; }
    let empty64 = parseInt64("");
    if (empty64.ok || empty64.error != 1 || empty64.position != 0) { return 26; }
    let bad64 = parseInt64("12x");
    if (bad64.ok || bad64.error != 2 || bad64.position != 2) { return 27; }
    let over64 = parseInt64("9223372036854775808");
    if (over64.ok || over64.error != 3) { return 28; }
    if (parseInt64("+42").value != Int64(42) || parseInt64("-").ok) { return 29; }
    let detail = parseIntDetail("12x");
    if (detail.ok || detail.error != 2 || detail.position != 2) { return 41; }
    if (parseIntDetail("").error != 1 || parseIntDetail("2147483648").error != 3) { return 47; }
    if (!parseIntDetail("-7").ok || parseIntDetail("-7").value != -7) { return 43; }
    let formatted = stringList();
    if (!formatted.push("Elite") || !formatted.push("42") || format("{} {}", formatted) != "Elite 42") { return 44; }
    if (format("{{{}}}", formatted) != "") { return 45; }
    let one = stringList();
    if (!one.push("ok") || format("{{{}}}", one) != "{ok}") { return 46; }

    let maxu = parseUInt64("18446744073709551615");
    if (!maxu.ok || maxu.value != UInt64(18446744073709551615)) { return 30; }
    if (parseUInt64("").error != 1 || parseUInt64("-1").error != 2) { return 31; }
    if (parseUInt64("18446744073709551616").error != 3 || parseUInt64("12a").position != 2) { return 32; }

    let hex = parseHex("0x2a");
    if (!hex.ok || hex.value != UInt64(42) || parseHex("FF").value != UInt64(255)) { return 33; }
    if (parseHex("").error != 1 || parseHex("0x").error != 2 || parseHex("0xg").position != 2) { return 34; }
    if (parseHex("10000000000000000").error != 3) { return 35; }

    if (!validUtf8("猫a") || utf8Count("猫a") != 2 || utf8Count("") != 0) { return 36; }
    let first = decodeUtf8("猫a", 0);
    if (!first.ok || first.value != 29483 || first.next != 3) { return 37; }
    let second = decodeUtf8("猫a", first.next);
    if (!second.ok || second.value != 97 || second.next != 4) { return 38; }
    if (decodeUtf8("猫a", 1).ok || decodeUtf8("猫a", 4).ok) { return 39; }
    if (utf8Count(view("a")) != 1 || !validUtf8(view(""))) { return 40; }

    return 42;
}
