struct PhiInput {
    let predecessor: Int;
    let value: Int;
}
specialize PhiInputs = std.Vector(PhiInput);

// Each instruction defines one value. Its index is the value ID.
// Within a block the vector order is execution order, before the terminator.
struct Instruction {
    let block: Int;
    let op: String;
    let kind: String;
    let left: Int;
    let right: Int;
    let inputs: PhiInputs;
}

specialize Instructions = std.Vector(Instruction);

func intValue(block: Int, literal: Int) -> Instruction {
    return Instruction(block, "int", "Int", literal, -1, makePhiInputs());
}
func binaryValue(block: Int, op: String, kind: String, a: Int, b: Int) -> Instruction {
    return Instruction(block, op, kind, a, b, makePhiInputs());
}
func addValue(block: Int, a: Int, b: Int) -> Instruction {
    return binaryValue(block, "Add", "Int", a, b);
}
func lessValue(block: Int, a: Int, b: Int) -> Instruction {
    return binaryValue(block, "Less", "Bool", a, b);
}
func phiInputsValue(block: Int, kind: String, inputs: PhiInputs) -> Instruction {
    return Instruction(block, "phi", kind, -1, -1, inputs);
}
func phiValue(block: Int, kind: String, fromA: Int, a: Int, fromB: Int, b: Int) -> Instruction {
    let inputs = makePhiInputs();
    inputs.push(PhiInput(fromA, a));
    inputs.push(PhiInput(fromB, b));
    return phiInputsValue(block, kind, inputs);
}

func boolValue(block: Int, literal: Bool) -> Instruction {
    if (literal) { return Instruction(block, "bool", "Bool", 1, -1, makePhiInputs()); }
    return Instruction(block, "bool", "Bool", 0, -1, makePhiInputs());
}
