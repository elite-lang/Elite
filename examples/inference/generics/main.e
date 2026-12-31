import inference;
import math;
struct Box { let value: Int; }
func main() -> Int {
    let x: Int16 = -2;
    let y: UInt16 = 22;
    let a = math.add(x, y);
    let b = add(b: x, a: y);
    let box = first(Box(2), true);
    if (pick(true) != 1 || pick(y) != 2 || pick(a) != 3) { return 0; }
    if (add(1.5, 2.0) != 3.5 || down(3) != 0) { return 0; }
    let left = keep(20);
    let right = keep(22);
    if (left(0) + right(0) != 42) { return 0; }
    let offset = 2;
    let composed = compose((x: Int) => x + offset, (y: Int) => y == 42);
    if (!composed(40)) { return 0; }
    if (!applyTo((x: _) => x == 42, 42)) { return 0; }
    let factory = (n: Int) => keep(n);
    if (invokeFactory(factory, 42) != 42) { return 0; }
    let pair: [Int; 2] = [42, 0];
    if (head(pair) != 42) { return 0; }
    if (readPtr(&pair[0]) != 42 || usePair((xs: _) => xs[1], 42) != 42) { return 0; }
    let wide = (n: Int64) => n;
    if (applyTo(wide, x) != -2) { return 0; }
    let initial: Int64 = math.zero();
    let id: Fn(Int, Int) = math.identity;
    let captured: _ = id(2);
    if (initial != 0 || apply((x: _) => x + captured, take(40)) != 42) { return 0; }
    return a + b + box.value;
}
