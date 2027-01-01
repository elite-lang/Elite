import library.compiler.ir;

func score(x: Int) -> Int {
    let total = 0;
    {
        defer total = total * 2;
        defer total = total + 1;
        total = 18;
    }
    match x {
        0 => { return 1 / x; },
        _ => { total += 2; }
    }
    defer total = 0;
    return match x {
        1 => { let bonus = 2; total + bonus },
        _ => 1 / (x - 1)
    };
}

func invoke() -> Int { return score(1); }

func main() -> Int {
    let fn = irFunction(irOf(invoke));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
