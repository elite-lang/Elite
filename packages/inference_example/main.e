import inference;

func widen(n: Int) -> Int64 { return n; }

func main() -> Int {
    let a: Int16 = -2;
    let b: UInt16 = 22;
    let add = (x: Int16) => (y: UInt16) => x + y;
    let items = [b, a];
    let extra = match true { true => b, false => a };
    let sum = add(a)(b);
    let fraction: Float32 = 0.5;
    let mixed = fraction + sum;
    if (typeName(typeOf(items[0])) != "Int32" || typeName(typeOf(mixed)) != "Float64") {
        return 0;
    }
    if (a < b && b > a && mixed == 20.5 && items[0] == extra) {
        return cast(Int, widen(sum + extra));
    }
    return 1;
}
