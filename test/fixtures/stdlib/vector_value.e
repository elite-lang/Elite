import ownership;
specialize Row = std.Vector(Int);
specialize Matrix = std.Vector(Row);

struct ReadOnly { let row: const Row; }
specialize Shared = std.SharedVector(Int);

func fill(row: Row) -> Void {
    for (let i = 0; i < 40; i++) { row.push(i); }
}

func main() -> Int {
    let row = makeRow();
    fill(row);
    if (row.size() != 40 || &row.state.slots[0] + 1 != &row.state.slots[1]) { return 1; }
    let other = row;
    if (other.state == row.state || &other.state.slots[0] == &row.state.slots[0]) { return 2; }
    other.set(0, 99);
    if (row.getOr(0, -1) != 0) { return 3; }
    let saved = other.state;
    let moved := other;
    if (moved.state != saved || moved.getOr(0, -1) != 99) { return 4; }
    let matrix = makeMatrix();
    for (let i = 0; i < 10; i++) { matrix.push(row); }
    matrix.insert(1, moved);
    matrix.removeAt(0);
    matrix.reverse();
    row.clear();
    let nested = matrix;
    matrix.clear();
    let last = nested.getOr(9, makeRow());
    if (last.getOr(0, -1) != 99) { return 5; }
    last.clear();
    if (nested.getOr(9, makeRow()).size() != 40) { return 6; }
    nested = nested;
    if (nested.size() != 10 || !nested.set(1, moved)) { return 7; }
    let a = ReadOnly(moved);
    let b = a;
    b.row.clear();
    if (a.row.size() != 40) { return 8; }
    let shared = makeShared();
    let alias = shared;
    alias.push(42);
    return shared.getOr(0, 0);
}
