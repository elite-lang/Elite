template Check(n: Int, b: Bool, s: String) {
    struct Self { let x: Int; }
    func get(v: Self) -> Int {
        if (b && s == "ok") { return v.x + n; }
        return 0;
    }
}

specialize Answer = Check(1 + 2 * 3, !false && 2 < 3, "o" + "k");

func read(x: Check(10 - 2 - 1, 1 < 2 && true, "ok")) -> Int {
    return x.get();
}

func grouped(x: Check(((1 + 1) * 3 + 1), true, "ok")) -> Int {
    return read(x);
}

func main() -> Int {
    return grouped(Check(7, true, "ok")(14)) + Answer(14).get();
}
