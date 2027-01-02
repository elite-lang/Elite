@comptime func restrictTo(S: Type, allowed: Type) -> Type {
    let result: Type = S & allowed;
    return result;
}

@comptime func excluding(S: Type, excluded: Type) -> Type {
    return S - excluded;
}

@comptime func accepts(S: Type, candidate: Type) -> Bool {
    return containsType(S, candidate);
}

func main() -> Int {
    let SmallInteger = restrictTo(Integer, Int8 | Int16);
    let Other = ~SmallInteger;
    let remaining = excluding(Any, Other);
    if (accepts(remaining, Int8) && accepts(SmallInteger, Int16) &&
        !accepts(SmallInteger, UInt8) && accepts(Other, Bool) &&
        !containsType(Never, Int) && containsType(Int32, Int)) {
        return 42;
    }
    return 1;
}
