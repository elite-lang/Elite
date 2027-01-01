import config;

func lookup(c: Config, offset: Int) -> Int {
    return c.data[c.index] + offset;
}

func main() -> Int {
    let cfg = eval(makeConfig(38));
    let offsets = eval(makeConfig(0).data);
    return lookup(cfg, offsets[1]);
}
