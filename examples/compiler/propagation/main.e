import compiler.propagation;

// Diamond with unequal path lengths and a self-loop on the join point.
func update(states: [Int;], point: Int) -> Bool {
    if (point == 1) { states[point] = 2; }
    if (point == 2) { states[point] = 1; }
    return true;
}
func combine(states: [Int;], from: Int, to: Int) -> Bool {
    let before = states[to];
    states[to] = before | states[from];
    return states[to] != before;
}
func main() -> Int {
    let states = new Int[5];
    defer delete[] states;
    for (let i = 0; i < 5; i++) { states[i] = 0; }
    let degree: Fn(Int, Int) = (p: Int) => if (p == 0) { 2 } else { 1 };
    let target: Fn(Int, Int, Int) = (p: Int, i: Int) => if (p == 0) { i + 1 } else { if (p == 1) { 4 } else { 3 } };
    let visit: Fn(Int, Bool) = (p: Int) => update(states, p);
    let merge: Fn(Int, Int, Bool, Bool) = (p: Int, q: Int, first: Bool) => combine(states, p, q);
    if (!propagatePoints(5, 0, 16, degree, target, visit, merge)) { return 1; }
    if (states[3] != 3) { return 2; }
    if (propagatePoints(5, 0, 1, degree, target, visit, merge)) { return 3; }
    return 42;
}
