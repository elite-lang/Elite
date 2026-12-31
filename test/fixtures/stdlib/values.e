specialize Position = std.Pair(Int, Int);
specialize Index = std.Map(Position, String);
specialize MaybeName = std.Option(String);
specialize Names = std.Vector(String);
specialize Parsed = std.Result(Names, String);
specialize Groups = std.Vector(Names);

operator <(a: Position, b: Position) -> Bool {
    return a.first < b.first || (a.first == b.first && a.second < b.second);
}

func parse(name: MaybeName) -> Parsed {
    if (!name.isSome()) { return errParsed("missing name"); }
    let words = makeNames();
    words.push(name.getOr(""));
    return okParsed(words);
}

func copyNames(names: Names) -> Names { return names.clone(); }

func main() -> Int {
    let table = makeIndex();
    table.put(Position(2, 1), "later");
    table.put(Position(1, 2), "earlier");
    if (table.keyOr(0, Position(0, 0)).first != 1) { return 1; }
    if (table.getOr(Position(2, 1), "") != "later") { return 2; }
    let empty = noneMaybeName();
    let failure = parse(empty);
    if (failure.isOk() || failure.errorOr("") != "missing name") { return 3; }
    let present = someMaybeName("Expr");
    let success = parse(present);
    let copy = success;
    success = failure;
    if (!copy.isOk() || success.isOk() || copy.errorOr("none") != "none") { return 4; }
    let list = copy.valueOr(makeNames());
    let groups = makeGroups();
    groups.push(list);
    let isolated = groups.cloneWith(copyNames);
    list.set(0, "Stmt");
    groups.clear();
    let original = isolated.getOr(0, makeNames());
    if (original.getOr(0, "") != "Expr") { return 5; }
    return 42;
}
