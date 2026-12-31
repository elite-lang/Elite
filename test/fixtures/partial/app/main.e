import lib;
func main() -> Int {
    let n = 10;
    return lib.add(lib.offset(n, lib.twice(2)), eval(lib.offset(1, 2)));
}
