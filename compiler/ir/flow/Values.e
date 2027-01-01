struct PhiInput {
    let predecessor: Int;
    let value: Int;
}
specialize PhiInputs = std.Vector(PhiInput);
specialize CallArguments = std.Vector(Int);

// Each instruction defines one value. Its index is the value ID.
// Within a block the vector order is execution order, before the terminator.
struct Instruction {
    let block: Int;
    let op: String;
    let kind: String;
    let left: Int;
    let right: Int;
    let inputs: PhiInputs;
    // For DirectCall, left is the function binding and arguments are SSA IDs.
    let arguments: CallArguments;
}

specialize Instructions = std.Vector(Instruction);

func intValue(block: Int, literal: Int) -> Instruction {
    return Instruction(block, "int", "Int", literal, -1, makePhiInputs(), makeCallArguments());
}
func binaryValue(block: Int, op: String, kind: String, a: Int, b: Int) -> Instruction {
    return Instruction(block, op, kind, a, b, makePhiInputs(), makeCallArguments());
}
func addValue(block: Int, a: Int, b: Int) -> Instruction {
    return binaryValue(block, "Add", "Int", a, b);
}
func lessValue(block: Int, a: Int, b: Int) -> Instruction {
    return binaryValue(block, "Less", "Bool", a, b);
}
func phiInputsValue(block: Int, kind: String, inputs: PhiInputs) -> Instruction {
    return Instruction(block, "phi", kind, -1, -1, inputs, makeCallArguments());
}
func phiValue(block: Int, kind: String, fromA: Int, a: Int, fromB: Int, b: Int) -> Instruction {
    let inputs = makePhiInputs();
    inputs.push(PhiInput(fromA, a));
    inputs.push(PhiInput(fromB, b));
    return phiInputsValue(block, kind, inputs);
}

func boolValue(block: Int, literal: Bool) -> Instruction {
    if (literal) { return Instruction(block, "bool", "Bool", 1, -1, makePhiInputs(), makeCallArguments()); }
    return Instruction(block, "bool", "Bool", 0, -1, makePhiInputs(), makeCallArguments());
}

func callValue(block: Int, kind: String, target: Int, args: CallArguments) -> Instruction {
    return Instruction(block, "DirectCall", kind, target, -1, makePhiInputs(), args);
}

// Only call results cross SSA boundaries as tuples. B6 checks nominal
// identity. The internal ABI records flattened Int/Bool leaves in order.
func tupleElement(kind: String, index: Int) -> String {
    if (index < 0 || index >= len(kind) - 6 || kind[0:6] != "Tuple:") { return ""; }
    let tag = kind[index + 6:index + 7];
    if (tag == "I") { return "Int"; }
    if (tag == "P") { return "Array"; }
    if (tag == "B") { return "Bool"; }
    return "";
}

func tupleWidth(kind: String) -> Int {
    let width = len(kind) - 6;
    if (width <= 0 || width > 1024) { return 0; }
    for (let i = 0; i < width; i++) {
        if (tupleElement(kind, i) == "") { return 0; }
    }
    return width;
}

func packValue(block: Int, kind: String, fields: CallArguments) -> Instruction {
    return Instruction(block, "Pack", kind, -1, -1, makePhiInputs(), fields);
}

func extractValue(block: Int, kind: String, source: Int, index: Int) -> Instruction {
    return Instruction(block, "Extract", kind, source, index, makePhiInputs(), makeCallArguments());
}

// First letter is the result, followed by the SSA operand kinds.
func arraySignature(op: String) -> String {
    if (op == "ArrayCheck" || op == "ArrayProduct") { return "III"; }
    if (op == "ArrayAlloc" || op == "ArrayRows") { return "PII"; }
    if (op == "ArrayFree") { return "IP"; }
    if (op == "ArrayLoad") { return "IPI"; }
    if (op == "ArrayStore") { return "IPII"; }
    if (op == "ArrayRow") { return "PPI"; }
    if (op == "ArrayReplace") { return "PPIP"; }
    return "";
}

func arrayKind(sig: String, index: Int) -> String {
    if (sig[index:index + 1] == "P") { return "Array"; }
    return "Int";
}
