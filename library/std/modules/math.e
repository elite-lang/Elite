import std.records;

func min(a: Int, b: Int) -> Int {
    if (a < b) { return a; }
    return b;
}

func max(a: Int, b: Int) -> Int {
    if (a > b) { return a; }
    return b;
}

func clamp(x: Int, low: Int, high: Int) -> Int {
    return min(max(x, low), high);
}

func min(a: Float, b: Float) -> Float {
    if (a < b) { return a; }
    return b;
}

func max(a: Float, b: Float) -> Float {
    if (a > b) { return a; }
    return b;
}

func clamp(x: Float, low: Float, high: Float) -> Float {
    return min(max(x, low), high);
}

func abs(x: Float) -> Float {
    if (x < 0.0) { return -x; }
    return x;
}

// Widen before negation so the magnitude of INT_MIN fits.
func abs(x: Int) -> Int64 {
    if (x < 0) { return Int64(0) - Int64(x); }
    return Int64(x);
}

func gcd(a: Int, b: Int) -> Int64 {
    let x = abs(a);
    let y = abs(b);
    while (y != Int64(0)) {
        let rest = x % y;
        x = y;
        y = rest;
    }
    return x;
}

@private func elite_parse_float(text: String, value: *Float) -> Int;
@private func elite_float_class(value: Float) -> Int;
@native @private func elite_format_float(value: Float) -> String;

func isNaN(value: Float) -> Bool { return elite_float_class(value) == 1; }
func isInf(value: Float) -> Bool { return elite_float_class(value) == 2; }
func isFinite(value: Float) -> Bool { return elite_float_class(value) == 0; }

specialize ParsedFloat = ValueResult(Float);

func parseFloat(s: String) -> ParsedFloat {
    let value = 0.0;
    if (elite_parse_float(s, &value) != 0) { return ParsedFloat(false, 0.0); }
    return ParsedFloat(true, value);
}

func toString(value: Float) -> String { return elite_format_float(value); }
