import lib;
func main() -> Int {
    let n = 20;
    {
        import alt;
        let a = lib.tools.build(n);
        if (alt.tools.build(n) != 21) { return 0; }
    }
    return tools.build(n).n + 2;
}
