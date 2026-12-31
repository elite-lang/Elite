import operations;

struct Point { let x: Int; let y: Int; }

func apply(f: Fn(Int, Int, Int), a: Int, b: Int) -> Int { return f(a, b); }

func main() -> Int {
    let add: Fn(Int, Int, Int) = operations.combine(Int);
    let multiply = operations.combine(Float);
    let point = operations.forward(Point, Point(10, 20), Point(0, 0));
    if (operations.forward(String, "El", "ite") != "Elite") { return 1; }
    if (multiply(2.0, 3.0) != 6.0) { return 2; }
    return apply(add, point.x, point.y) + operations.combine(Int, 5, 7);
}
