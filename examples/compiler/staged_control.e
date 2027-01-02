// Generate the scoring function once. The row and cutoff arrive at runtime.
struct Row { let first: Int; let flag: Bool; let last: Int; }

func offset(n: Int) -> Fn(Int, Int) {
    return (x: Int) => x + n;
}

func score(T: Type, row: T, cutoff: Int) -> Int {
    let total = 0;
    for (field in fields(T)) {
        if (sameType(field.type, Int)) {
            let n = field.get(row);
            if (n < cutoff) { continue; }
            total += n;
        }
    }
    return total;
}

func main() -> Int {
    let fn = irNewFunction(Int);
    let x = fn.parameter(Int);
    fn.ret(fn.inline(offset(2), x));
    let adjust = functionOf(fn.build());
    return adjust(score(Row, Row(1, true, 40), 10));
}
