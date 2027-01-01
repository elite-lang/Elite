struct PhiInput { let pred: Int; let value: Int; }
specialize PhiInputs = std.Vector(PhiInput);

// Each instruction defines one value. Its index is the value ID.
// Within a block the vector order is execution order, before the terminator.
struct Instruction {
    let block: Int;
    let op: String;
    let kind: String;
    let left: Int;
    let right: Int;
    let incoming: PhiInputs;
}

specialize Instructions = std.Vector(Instruction);

func intValue(block: Int, literal: Int) -> Instruction {
    return Instruction(block, "int", "Int", literal, -1, makePhiInputs());
}
func addValue(block: Int, a: Int, b: Int) -> Instruction {
    return Instruction(block, "add", "Int", a, b, makePhiInputs());
}
func lessValue(block: Int, a: Int, b: Int) -> Instruction {
    return Instruction(block, "less", "Bool", a, b, makePhiInputs());
}
func phiValue(block: Int, kind: String, fromA: Int, a: Int, fromB: Int, b: Int) -> Instruction {
    let inputs = makePhiInputs();
    inputs.push(PhiInput(fromA, a));
    inputs.push(PhiInput(fromB, b));
    return mergeValue(block, kind, inputs);
}

func mergeValue(block: Int, kind: String, inputs: PhiInputs) -> Instruction {
    return Instruction(block, "phi", kind, -1, -1, inputs);
}

func phiInput(inst: Instruction, index: Int) -> PhiInput {
    return inst.incoming.getOr(index, PhiInput(-1, -1));
}

func boolValue(block: Int, literal: Bool) -> Instruction {
    if (literal) { return Instruction(block, "bool", "Bool", 1, -1, makePhiInputs()); }
    return Instruction(block, "bool", "Bool", 0, -1, makePhiInputs());
}
