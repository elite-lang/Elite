import syntax library.result;
specialize Number = std.Result(Int, String);
specialize Flag = std.Result(Bool, String);

func increment(p: *Int) -> Void { *p = *p + 1; }
func fetch(p: *Int, fail: Bool) -> Number {
    increment(p);
    if (fail) { return errNumber("missing"); }
    return okNumber(21);
}

func check(p: *Int, fail: Bool) -> Flag {
    defer increment(p);
    let a = fetch(p, false)?;
    if (a == 21) {
        defer increment(p);
        let b: Int = fetch(p, fail)?;
        return okFlag(a + b == 42);
    }
    return errFlag("unreachable");
}

specialize Items = std.Vector(Int);
specialize Batch = std.Result(Items, String);

func transfer(batch: Batch) -> Batch {
    let items = batch?;
    items.push(42);
    return okBatch(items);
}

func main() -> Int {
    let count = 0;
    let success = check(&count, false);
    if (count != 4 || success.isError() || !success.valueOr(false)) { return 1; }
    let failure = check(&count, true);
    if (count != 8 || !failure.isError() || failure.errorOr("") != "missing") { return 2; }
    let items = makeItems();
    let batch = okBatch(items);
    let copy = transfer(batch);
    if (!copy.isOk() || items.size() != 0 || copy.valueOr(makeItems()).getOr(0, 0) != 42) { return 3; }
    return 42;
}
