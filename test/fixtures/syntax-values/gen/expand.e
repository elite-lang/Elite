@private func increment(x: Int) -> Int { return x + 1; }
@public func plusOne(e: Syntax) -> Syntax {
    return quote { increment($(e)) };
}
