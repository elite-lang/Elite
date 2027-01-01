import library.compiler.ir;

struct Scores {
    let points: [Int; 2];
    let bonus: Int;
}

func adjusted(input: Scores) -> Scores {
    let copy = input;
    let i = 0;
    copy.points[i++] += copy.bonus;
    copy.bonus = i;
    return copy;
}

func compute() -> Int {
    let original = Scores([18, 0], 5);
    let result = adjusted(original);
    return original.points[0] + result.points[0] + result.bonus;
}

func invoke() -> Int { return compute(); }

func main() -> Int {
    let fn = irFunction(irOf(invoke));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
