func integers(T: Type, prefix: String) -> Type {
    let input = fields(T);
    let output = fields();
    for (let i = 0; i < input.length; i++) {
        let f = input[i];
        if (!isInteger(f.type)) { continue; }
        output = output.append(prefix + f.name, f.type);
    }
    return recordOf(output);
}
