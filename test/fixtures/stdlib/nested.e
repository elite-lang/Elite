import std.hash;
specialize Matrix = std.Vector(std.Vector(Int));
specialize Index = std.HashMap(String, std.HashSet(String));

func first(row: std.Vector(Int)) -> Int { return row.getOr(0, 0); }

func main() -> Int {
    let matrix = makeMatrix();
    let row = std.Vector(Int)();
    row.push(42);
    matrix.push(row);
    let copy = matrix.getOr(0, std.Vector(Int)());
    let index = makeIndex();
    let names = std.HashSet(String)();
    names.add("Expr");
    index.put("root", names);
    let found = index.getOr("root", std.HashSet(String)());
    if (!found.contains("Expr")) { return 1; }
    let nested = std.HashMap(String, std.HashSet(String))();
    nested.put("next", found);
    let check = nested.getOr("next", std.HashSet(String)());
    if (!check.contains("Expr")) { return 2; }
    let pair = std.Pair(Int, String)(first(copy), "ok");
    return pair.first;
}
