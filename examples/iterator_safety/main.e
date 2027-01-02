import safety;
specialize Row = std.Vector(Int);

func read(row: Row, i: Int) -> Int { return row.getOr(i, 0); }
func invalidate(row: Row, i: Int) -> Int { row.clear(); return i; }
func traverse(row: Row, f: Fn(Row, Int, Int)) -> Int {
    let sum = 0;
    for (let i = 0; i < row.size(); i++) { sum = sum + f(row, i); }
    return sum;
}
func sumRow(row: Row) -> Int { return traverse(row, read); }
let protect = safety.forbidDuring(sumRow, clear);

func main() -> Int {
    let row = makeRow();
    row.push(40);
    row.push(2);
    return sumRow(row);
}
