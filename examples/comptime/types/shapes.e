@private func square(T: Type, side: Int) -> Type {
    return arrayOf(T, side, side);
}

func matrix(T: Type, column: Int, side: Int) -> Type {
    if (isStruct(T)) {
        return square(fields(T)[column].type, side);
    }
    return square(T, side);
}

func firstField(T: Type) -> Type {
    return fields(T)[0].type;
}
