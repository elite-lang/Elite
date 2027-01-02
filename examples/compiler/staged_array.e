struct Config { let data: [Int; 2]; let active: Bool; }

@comptime func configure(seed: Int) -> Config {
    let original = Config([seed, 0], true);
    let copy = original;
    for (let i = 0; i < len(copy.data); i++) {
        copy.data[i] += 1;
    }
    if (original.data[1] != 0) { return original; }
    return copy;
}

func total(c: Config) -> Int {
    if (c.active) { return c.data[0] + c.data[1]; }
    return 0;
}

func main() -> Int { return total($(configure(40))); }
