import library.compiler.ir;

func twice(x: Int) -> Int { return x * 2; }

func sum(n: Int) -> Int {
    let total = 0;
    for (let i = 0; i < n; i++) {
        if (i == 0) { continue; }
        total += twice(i);
    }
    let remaining = n;
    while (remaining > 0) {
        total += 2;
        remaining--;
    }
    return total;
}

func compute() -> Int { return sum(6); }

func main() -> Int {
    let fn = irFunction(irOf(compute));
    let result = foldIRInt(irReturnValue(irStatement(irBody(fn), 0)));
    return result.value;
}
