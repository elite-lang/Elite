// Same numeric families as inference.acceptType. This package defines a
// machine word as a signed or unsigned 32-bit integer.
@comptime func Word(family: Int, bits: Int, name: String) -> Bool {
    return family < 2 && bits == 32;
}

@comptime func BoxedWord(T: Type) -> Bool {
    if (typeArgumentCount(T) != 1) { return false; }
    let element = typeArgument(T, 0);
    if (!sameType(element, Int)) { return false; }
    return hasField(T, "value", element);
}
