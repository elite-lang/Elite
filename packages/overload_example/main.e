import inference;
import ops;

func main() -> Int {
    let small: UInt16 = 5;
    let wide: Int64 = 5;
    let f: Fn(Int, Int) = score;
    let i = 1;
    let n = combine(y: i++, x: i++);
    if (n != 21 || i != 3 || f(5) != 10 || small.score() != 10) { return 0; }
    return ops.score(wide) + score(small) + combine(1);
}
