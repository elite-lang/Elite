import std.math;

func main() -> Int {
    if (min(1.5, -2.0) != -2.0 || max(1.5, -2.0) != 1.5) { return 1; }
    if (clamp(4.0, 0.0, 3.0) != 3.0 || abs(-2.5) != 2.5 || abs(2.5) != 2.5) { return 2; }
    let parsed = parseFloat("42.5");
    if (!parsed.ok || parsed.value != 42.5) { return 3; }
    if (parseFloat("").ok || parseFloat(" 1").ok || parseFloat("1 ").ok || parseFloat("1x").ok) { return 4; }
    if (parseFloat("-0.25").value != -0.25 || parseFloat("1e2").value != 100.0) { return 5; }
    let text = toString(parsed.value);
    let again = parseFloat(text);
    if (!again.ok || again.value != parsed.value) { return 6; }
    let third = parseFloat(toString(0.1));
    if (!third.ok || third.value != 0.1) { return 7; }
    if (!isFinite(1.5) || isNaN(1.5) || isInf(1.5)) { return 8; }
    let nan = 0.0 / 0.0;
    let inf = 1.0 / 0.0;
    if (!isNaN(nan) || isFinite(nan) || !isInf(inf) || isFinite(inf)) { return 9; }
    return 42;
}
