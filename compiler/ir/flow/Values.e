// Each instruction defines one value. Its index is the value ID.
// Within a block the vector order is execution order, before the terminator.
struct Instruction {
    let block: Int;
    let op: String;
    let kind: String;
    let left: Int;
    let right: Int;
    let leftPred: Int;
    let rightPred: Int;
}

specialize Instructions = std.Vector(Instruction);

func intValue(block: Int, literal: Int) -> Instruction {
    return Instruction(block, "int", "Int", literal, -1, -1, -1);
}
func addValue(block: Int, a: Int, b: Int) -> Instruction {
    return Instruction(block, "add", "Int", a, b, -1, -1);
}
func lessValue(block: Int, a: Int, b: Int) -> Instruction {
    return Instruction(block, "less", "Bool", a, b, -1, -1);
}
func phiValue(block: Int, kind: String, fromA: Int, a: Int, fromB: Int, b: Int) -> Instruction {
    return Instruction(block, "phi", kind, a, b, fromA, fromB);
}

func boolValue(block: Int, literal: Bool) -> Instruction {
    if (literal) { return Instruction(block, "bool", "Bool", 1, -1, -1, -1); }
    return Instruction(block, "bool", "Bool", 0, -1, -1, -1);
}
