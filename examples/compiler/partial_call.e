func offset(@comptime stride: Int, x: Int) -> Int { return stride * x; }
func main() -> Int {
    let n = 6;
    let a = offset(2, n++);
    let b = offset(x: n++, stride: 3);
    return a + b + n + 1;
}
