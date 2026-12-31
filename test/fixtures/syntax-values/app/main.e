import gen;
func increment(x: Int) -> Int { return 0; }
func main() -> Int {
    let x = 40;
    let saved = gen.plusOne(quote { x });
    return @plusOne($(saved));
}
