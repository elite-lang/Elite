template Sample(scale: Float, threshold: Float32, small: UInt8, large: UInt64) {
    struct Self { let x: Int; }
    func factor(s: Self) -> Float { return scale; }
    func limit(s: Self) -> Float32 { return threshold; }
    func low(s: Self) -> UInt8 { return small; }
    func high(s: Self) -> UInt64 { return large; }
}

func read(s: Sample(0.25 + 0.25, 16777216.0, 255, 18446744073709551615)) -> Int {
    if (s.factor() != 0.5 || s.limit() != 16777216.0) { return 0; }
    if (s.low() != 255 || s.high() != 18446744073709551615) { return 0; }
    return s.x;
}

func main() -> Int {
    return read(Sample(0.5, 16777217.0, 255, 18446744073709551615)(42));
}
