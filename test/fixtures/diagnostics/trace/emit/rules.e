func makeBad(name: Syntax) -> Syntax {
    return quote { func broken() -> Int { return unknown; } };
}
