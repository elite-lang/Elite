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

@comptime func BoxedField(T: Type, key: String, element: Type) -> Bool {
    if (typeArgumentCount(T) != 1) { return false; }
    if (!sameType(typeArgument(T, 0), element)) { return false; }
    return hasField(T, key, element);
}

// Apply the supplied constraint to the element instead of the enclosing box.
@comptime func BoxOf(T: Type, rule: Constraint) -> Bool {
    if (typeArgumentCount(T) != 1) { return false; }
    let element = typeArgument(T, 0);
    if (!hasField(T, "value", element)) { return false; }
    return rule(element);
}
