import safety;
specialize Row = std.Vector(Int);

struct Cursor { let row: *Row; let index: Int; }
func begin(row: *Row) -> Cursor { return Cursor(row, 0); }
func current(it: Cursor) -> Int { return (*it.row).getOr(it.index, 0); }
func keep(value: Int) -> Bool { return value > 0; }
let Invalidate = push | insert | removeAt | clear | reverse | reserve | pop | eraseIf | sortBy;
let protect = safety.forbidWhileLive(begin, Invalidate);
func main() -> Int {
    let row = makeRow();
    row.push(42);
    let it = begin(&row);
    let copy = it;
    let value = current(copy);
    row.clear();
    return value;
}

let Traverse = filter | filterNot | findIf | countIf | any | all;
let traversal = safety.forbidDuring(Traverse, Invalidate);
func positives(row: Row) -> Row { return row.filter(keep); }
func countPositive(row: Row) -> Int { return row.countIf(keep); }
func hasPositive(row: Row) -> Bool { return row.any(keep); }
func allPositive(row: Row) -> Bool { return row.all(keep); }
func removePositive(row: Row) -> Int { return row.eraseIf(keep); }
