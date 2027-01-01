func project(T: Type, column: Int, label: String) -> Type {
    let field = fields(T)[column];
    return recordOf(label, field.type, "valid", Bool);
}
