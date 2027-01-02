import test.fixtures.bootstrap.flowtest;
import compiler.ir.ssa.Scalar;
import compiler.ir.flow;
import compiler.analysis.dataflow;
import compiler.translater.Reflection;

func positive(n: Int) -> Bool { return n > 0; }
func pair(a: Int, b: Int, flag: Bool) -> Int {
    if (flag) { return a * 10 + b; }
    return b;
}
func caller(n: Int) -> Int {
    let i = n;
    positive(i++);
    return pair(i++, i, positive(n)) + i;
}

func main() -> Int {
    let entry = projectFlow(irOf(caller));
    let combine = projectFlow(irOf(pair));
    let predicate = projectFlow(irOf(positive));
    let sources = makeProjections();
    sources.push(entry.text);
    sources.push(combine.text);
    if (lowerProgram(sources, scalarProgram()).message != "unresolved call target") { return 1; }
    sources.push(predicate.text);
    let program = scalarProgram();
    if (!lowerProgram(sources, program).ok) { return 2; }
    for (let i = 0; i < 8; i++) {
        let args = makeFlowQueue();
        args.push(i);
        if (executeProgram(program, 0, args) != caller(i)) { return 3; }
    }
    sources.push(predicate.text);
    if (lowerProgram(sources, scalarProgram()).message != "invalid or duplicate function binding") { return 4; }
    // A forged call must not be able to bypass signature or dominance checks.
    let inputs = makeProjections();
    inputs.push("Int 1 1 1\narity 0 1 1\ncallInt 2 1 1\nreturn 0 1 1\n");
    inputs.push("Int 2 1 1\nparamInt 3 1 1\nread 3 1 1\nreturn 0 1 1\n");
    if (lowerProgram(inputs, scalarProgram()).message != "call arity mismatch") { return 5; }
    inputs.set(0, "Int 1 1 1\nbool 1 1 1\narity 1 1 1\ncallInt 2 1 1\nreturn 0 1 1\n");
    if (lowerProgram(inputs, scalarProgram()).message != "call argument type mismatch") { return 6; }
    inputs.set(0, "Bool 1 1 1\nint 1 1 1\narity 1 1 1\ncallBool 2 1 1\nreturn 0 1 1\n");
    if (lowerProgram(inputs, scalarProgram()).message != "call result type mismatch") { return 7; }
    let blocks = makeFlowBlocks();
    blocks.push(returnValueId(0));
    let code = makeInstructions();
    let future = makeCallArguments();
    future.push(1);
    let sig = program.signatures.getOr(2, ScalarSignature(-1, "", makeSlotTypes()));
    code.push(callValue(0, "Bool", sig.binding, future));
    code.push(intValue(0, 1));
    if (verifyLinkedSSA(blocks, code, "Bool", program.signatures).message != "call argument unavailable") { return 8; }
    // Tuple results must have the exact shape and dominate every projection.
    let fields = makeCallArguments();
    fields.push(0);
    fields.push(1);
    let packed = makeInstructions();
    packed.push(intValue(0, 7));
    packed.push(boolValue(0, true));
    packed.push(packValue(0, "Tuple:IB", fields));
    packed.push(extractValue(0, "Bool", 2, 1));
    blocks.set(0, returnValueId(3));
    if (!verifySSA(blocks, packed, "Bool").ok) { return 9; }
    packed.set(3, extractValue(0, "Bool", 2, 2));
    if (verifySSA(blocks, packed, "Bool").message != "invalid tuple projection") { return 10; }
    packed.set(3, extractValue(0, "Bool", 2, 0));
    if (verifySSA(blocks, packed, "Bool").message != "invalid tuple projection") { return 11; }
    packed.set(2, packValue(0, "Tuple:BI", fields));
    if (verifySSA(blocks, packed, "Bool").message != "tuple field type mismatch") { return 12; }
    packed.set(2, packValue(0, "Tuple:I", fields));
    if (verifySSA(blocks, packed, "Bool").message != "invalid tuple operands") { return 13; }
    fields.set(1, 3);
    packed.set(2, packValue(0, "Tuple:IB", fields));
    if (verifySSA(blocks, packed, "Bool").message != "tuple field unavailable") { return 14; }
    blocks.set(0, returnValueId(0));
    code.set(0, binaryValue(0, "string", "String", 1, -1));
    if (verifyLinkedSSA(blocks, code, "String", program.signatures, 1).message != "invalid string literal") { return 15; }
    code.set(0, binaryValue(0, "Length", "Int", 1, -1));
    if (verifySSA(blocks, code, "Int").message != "invalid string length") { return 16; }
    code.set(0, binaryValue(0, "int64", "Int64", 5, 0));
    code.set(1, binaryValue(0, "Extend", "Int64", 0, -1));
    if (verifySSA(blocks, code, "Int64").message != "invalid conversion or array operand") { return 17; }
    let elements = makeCallArguments();
    elements.push(0);
    code.set(1, Instruction(0, "Strings", "[String;2]", -1, -1, makePhiInputs(), elements));
    if (verifySSA(blocks, code, "Int64").message != "invalid array shape") { return 18; }
    code.set(1, Instruction(0, "Strings", "[String;1]", -1, -1, makePhiInputs(), elements));
    if (verifySSA(blocks, code, "Int64").message != "invalid array element") { return 19; }
    return 0;
}
