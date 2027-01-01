import library.compiler.ir;

struct Scores {
    let points: [Int; 2];
    let bonus: Int;
}

func compute(x: Int) -> Int {
    let scores: Scores;
    scores.points[1] = x;
    scores.points[1] += 1;
    scores.points[0] = scores.points[1] - 1;
    scores.bonus = 1;
    let copy = scores;
    scores.points[0] = 0;
    return copy.points[0] + copy.points[1] + copy.bonus;
}

func invoke() -> Int { return compute(20); }

func main() -> Int {
    let fn = irFunction(irOf(invoke));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
