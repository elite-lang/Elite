import ownership;
func bump(n: mut ref Int) -> Int {
    n += 1;
    return n;
}
func read(n: ref Int) -> Int { return n; }
func main() -> Int {
    let count = 40;
    let view = ref count;
    let before = view;
    bump(mut ref count);
    let next := count;
    return read(ref next) + 1;
}
