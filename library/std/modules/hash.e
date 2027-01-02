import std.strings;

// Stable, non-cryptographic hash codes. Overload both functions for record keys.
func hashKey(key: Int) -> Int { return key; }
func hashKey(key: Bool) -> Int {
    if (key) { return 1; }
    return 0;
}
func hashKey(key: String) -> Int {
    let v = view(key);
    let h = Int64(0);
    for (let i = 0; i < len(v); i++) {
        h = (h * Int64(131) + Int64(v[i])) % Int64(2147483647);
    }
    return Int(h);
}
func keysEqual(a: Int, b: Int) -> Bool { return a == b; }
func keysEqual(a: Bool, b: Bool) -> Bool { return a == b; }
func keysEqual(a: String, b: String) -> Bool { return a == b; }
