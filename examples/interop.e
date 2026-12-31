func adjustScore(x: Int) -> Int;

@private func twice(x: Int) -> Int { return x * 2; }

func score(x: Int) -> Int {
    return adjustScore(twice(x));
}

func positive(x: Int) -> Bool {
    return x > 0;
}
