template Box(flag: Bool) {
    struct Self {
        @comptime if (flag) { let n: Int; } else { let other: Bool; }
    }
    func readSelf(x: Self) -> Int {
        @comptime if (flag) { return x.n; } else { return 0; }
    }
}
specialize Number = Box(true);
func main() -> Int { return readNumber(Number(42)); }
