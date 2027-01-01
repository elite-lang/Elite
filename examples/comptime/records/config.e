struct Config {
    let data: [Int; 2];
    let index: Int;
}

func makeConfig(seed: Int) -> Config {
    let values: [Int; 2] = [seed, seed];
    let original = Config(values, 0);
    let copy = original;
    copy.index++;
    copy.data[copy.index] = original.data[0] + 2;
    return copy;
}
