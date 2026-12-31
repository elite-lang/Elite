struct Box { let number: Int = 40; }
enum Side { Left, Right }
func pick(side: Side, data: [Int; 2]) -> Fn(Int, Int) {
    return (offset: Int) => offset + match side {
        Side.Left => data[0], Side.Right => data[1]
    };
}
func answer() -> Int {
    let a = Box();
    let f = pick(Side.Left, [a.number, 0]);
    return f(2);
}
