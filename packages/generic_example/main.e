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
    return a + b + box.value;
}
