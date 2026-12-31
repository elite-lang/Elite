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
