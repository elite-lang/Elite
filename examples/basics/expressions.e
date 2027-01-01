// A block's last expression supplies its value. Only the chosen branch runs.
func main() -> Int {
    let flags = 1;
    flags <<= 2;
    let offset = 0;
    let base = if ((flags & 4) != 0) {
        let n = ++offset;
        20 + n
    } else { 0 };

    let twice: Fn(Int, Int) = (x: Int) => {
        let doubled = x * 2;
        doubled
    };
    return match offset {
        1 => { let result = twice(base); result },
        _ => 0
    };
}
