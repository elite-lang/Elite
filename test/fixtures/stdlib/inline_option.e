specialize Maybe = std.Option(Int);
specialize Names = std.Vector(String);
specialize MaybeNames = std.Option(Names);
specialize Batch = std.Result(Names, String);

func main() -> Int {
    let some = someMaybe(42);
    let copy = some;
    if (!copy.isSome() || copy.getOr(0) != 42) { return 1; }
    let empty = noneMaybe();
    if (empty.isSome() || empty.getOr(7) != 7) { return 2; }

    let names = makeNames();
    names.push("Expr");
    let held = someMaybeNames(names);
    let alias = held;
    names.push("Stmt");
    if (!alias.isSome() || alias.getOr(makeNames()).size() != 1 || alias.getOr(makeNames()).getOr(0, "") != "Expr") { return 3; }
    let missing = noneMaybeNames();
    if (missing.isSome() || missing.getOr(makeNames()).size() != 0) { return 4; }

    let ok = okBatch(names);
    let same = ok;
    names.set(0, "Decl");
    if (!same.isOk() || same.valueOr(makeNames()).getOr(0, "") != "Expr") { return 5; }
    let bad = errBatch("missing long " + "payload");
    if (!bad.isError() || bad.errorOr("") != "missing long payload") { return 6; }
    return 42;
}
