import std.strings;

// Fixed-size String arrays retain their length in the SSA type.
func stringCount(kind: String) -> Int {
    if (!startsWith(kind, "[String;") || len(kind) < 10) { return 0; }
    let count = parseInt(view(kind)[8:len(kind) - 1]);
    if (!count.ok || count.value < 1 || count.value > 1024 ||
        kind != "[String;" + toString(count.value) + "]") { return 0; }
    return count.value;
}

func wideLiteral(inst: Instruction) -> Int64 {
    return Int64(inst.right) * 4294967296 + Int64(UInt32(inst.left));
}

func wideText(n: UInt64) -> String { return toString(n); }

struct PhiInput {
    let predecessor: Int;
    let value: Int;
}
specialize PhiInputs = std.SharedVector(PhiInput);
specialize CallArguments = std.SharedVector(Int);

// Each instruction defines one value. Its index is the value ID.
// Within a block the vector order is execution order, before the terminator.
struct Instruction {
    let block: Int;
    let op: String;
    let kind: String;
    let left: Int;
    let right: Int;
    let inputs: PhiInputs;
    // DirectCall and Closure use a target binding, IndirectCall a callee SSA ID.
    // Arguments hold SSA IDs of captures for Closure and actuals for calls.
    let arguments: CallArguments;
}

specialize Instructions = std.SharedVector(Instruction);

func intValue(block: Int, literal: Int) -> Instruction {
    return Instruction(block, "int", "Int", literal, -1, makePhiInputs(), makeCallArguments());
}
func unaryScalarType(op: String) -> String {
    if (op == "Not") { return "Bool"; }
    if (op == "Negate" || op == "Complement") { return "Int"; }
    return "";
}

func integerBinary(op: String) -> Bool {
    return op == "Add" || op == "Subtract" || op == "Multiply" ||
        op == "Divide" || op == "Remainder" || op == "BitAnd" || op == "BitOr" ||
        op == "BitXor" || op == "ShiftLeft" || op == "ShiftRight";
}

func unaryValue(block: Int, op: String, operand: Int) -> Instruction {
    return Instruction(block, op, unaryScalarType(op), operand, -1, makePhiInputs(), makeCallArguments());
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

@private func tupleLeafEnd(kind: String, start: Int) -> Int {
    if (start >= len(kind)) { return start; }
    if (kind[start:start + 1] != "{") { return start + 1; }
    let i = start + 1;
    while (i < len(kind) && kind[i:i + 1] != "}") { i++; }
    if (i >= len(kind)) { return start; }
    return i + 1;
}

// Only call results cross SSA boundaries as tuples. B6 checks nominal
// identity. The internal ABI records flattened Int/Int64/Bool/String leaves in order.
// Pointer leaves use braces so a record address keeps its full layout.
func tupleElement(kind: String, index: Int) -> String {
    if (index < 0 || len(kind) < 6 || kind[0:6] != "Tuple:") { return ""; }
    let pos = 6;
    let i = 0;
    while (pos < len(kind)) {
        let end = tupleLeafEnd(kind, pos);
        if (end <= pos) { return ""; }
        if (i == index) {
            if (kind[pos:pos + 1] == "{") { return kind[pos + 1:end - 1]; }
            let tag = kind[pos:end];
            if (tag == "I") { return "Int"; }
            if (tag == "P") { return "Array"; }
            if (tag == "B") { return "Bool"; }
            if (tag == "L") { return "Int64"; }
            if (tag == "S") { return "String"; }
            return "";
        }
        i++;
        pos = end;
    }
    return "";
}

func tupleWidth(kind: String) -> Int {
    if (len(kind) < 6 || kind[0:6] != "Tuple:") { return 0; }
    let width = 0;
    let pos = 6;
    while (pos < len(kind)) {
        if (tupleElement(kind, width) == "") { return 0; }
        let end = tupleLeafEnd(kind, pos);
        if (end <= pos) { return 0; }
        width++;
        pos = end;
        if (width > 1024) { return 0; }
    }
    if (width <= 0) { return 0; }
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
