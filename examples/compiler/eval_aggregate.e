import library.compiler.evaluator;

struct Scores {
    let points: [Int; 2];
    let bonus: Int;
}

func makeScores(x: Int) -> Scores {
    let scores: Scores;
    scores.points[1] = x + 1;
    scores.points[0] = x;
    scores.bonus = 1;
    return scores;
}

func main() -> Int {
    let scores = eval(makeScores(20));
    return scores.points[0] + scores.points[1] + scores.bonus;
}
