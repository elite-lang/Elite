import compiler.ir.lowering;
import compiler.ir.flow;
import compiler.analysis;

// Packed results are immutable snapshots. All frames in one test share
// the same index space so a returned value survives its callee.
specialize WideValues = std.Vector(Int64);
specialize PackedResults = std.Vector(FlowQueue);

// Read all phis from the predecessor snapshot before executing a block.
func execute(f: ScalarFlow, arg: Int) -> Int {
    let args = makeFlowQueue();
    args.push(arg);
    let fuel = makeFlowQueue();
    fuel.push(300);
    return runBody(scalarProgram(), f, args, fuel, 0, makePackedResults(), makeWideValues());
}

func executeProgram(program: ScalarProgram, index: Int, args: FlowQueue) -> Int {
    let fuel = makeFlowQueue();
    fuel.push(10000);
    let entry = program.bodies.getOr(index, scalarFlow());
    let session = ScalarProgram(program.signatures, program.bodies, program.literals.clone());
    return runBody(session, entry, args, fuel, 0, makePackedResults(), makeWideValues());
}

@private func runBody(program: ScalarProgram, f: ScalarFlow, args: FlowQueue, fuel: FlowQueue, depth: Int, results: PackedResults, wide: WideValues) -> Int {
    if (depth > 64) { return -1004; }
    let values = makeFlowQueue();
    for (let i = 0; i < f.code.size(); i++) { values.push(0); }
    let block = 0;
    let pred = -1;
    while (fuel.getOr(0, 0) > 0) {
        fuel.set(0, fuel.getOr(0, 0) - 1);
        let incoming = values.clone();
        for (let i = 0; i < f.code.size(); i++) {
            let inst = f.code.getOr(i, intValue(-1, 0));
            if (inst.block != block) { continue; }
            let op = inst.op;
            let x = values.getOr(inst.left, 0);
            let y = values.getOr(inst.right, 0);
            let lhs = f.code.getOr(inst.left, intValue(-1, 0));
            let v = 0;
            if (op == "phi") {
                let found = false;
                for (let j = 0; j < inst.inputs.size(); j++) {
                    let edge = inst.inputs.getOr(j, PhiInput(-1, -1));
                    if (edge.predecessor == pred) {
                        v = incoming.getOr(edge.value, 0);
                        found = true;
                    }
                }
                if (!found) { return -1000; }
            } else if (op == "Count") {
                let elements = results.getOr(x, makeFlowQueue());
                v = elements.size();
            } else if (op == "Index") {
                let elements = results.getOr(x, makeFlowQueue());
                if (y < 0 || y >= elements.size()) { return -1010; }
                v = elements.getOr(y, -1);
            } else if (op == "Pack" || op == "Strings") {
                let fields = makeFlowQueue();
                for (let j = 0; j < inst.arguments.size(); j++) {
                    fields.push(values.getOr(inst.arguments.getOr(j, -1), -1008));
                }
                v = results.size();
                results.push(fields);
            } else if (op == "Extract") {
                let fields = results.getOr(x, makeFlowQueue());
                v = fields.getOr(inst.right, -1009);
            } else if (op == "DirectCall") {
                let index = signatureIndex(program.signatures, inst.left);
                if (index < 0) { return -1005; }
                let callee = program.bodies.getOr(index, scalarFlow());
                let actuals = makeFlowQueue();
                for (let j = 0; j < inst.arguments.size(); j++) {
                    actuals.push(values.getOr(inst.arguments.getOr(j, -1), -1006));
                }
                v = runBody(program, callee, actuals, fuel, depth + 1, results, wide);
            } else if (op == "parameter") { v = args.getOr(inst.left, -1007); }
            else if (op == "int" || op == "bool" || op == "string") { v = inst.left; }
            else if (op == "Length") { v = len(program.literals.getOr(x, "")); }
            else if (op == "Concat") {
                v = program.literals.size();
                program.literals.push(program.literals.getOr(x, "") + program.literals.getOr(y, ""));
            } else if (op == "Slice") {
                let src = program.literals.getOr(values.getOr(inst.arguments.getOr(0, -1), -1), "");
                let lo = values.getOr(inst.arguments.getOr(1, -1), -1);
                let hi = values.getOr(inst.arguments.getOr(2, -1), -1);
                if (lo < 0 || lo > hi || hi > len(src)) { return -1008; }
                v = program.literals.size();
                program.literals.push(src[lo:hi]);
            } else if ((op == "Equal" || op == "NotEqual") && lhs.kind == "String") {
                let same = program.literals.getOr(x, "") == program.literals.getOr(y, "");
                if (same == (op == "Equal")) { v = 1; }
            }
            else if (op == "int64" || op == "Extend") {
                v = wide.size();
                if (op == "Extend") { wide.push(Int64(x)); }
                else { wide.push(wideLiteral(inst)); }
            } else if (lhs.kind == "Int64") {
                // The Int register file stores indices shared by all call frames.
                let a = wide.getOr(x, Int64(0));
                let b = wide.getOr(y, Int64(0));
                if (inst.kind == "Int64") {
                    v = wide.size();
                    if (op == "Add") { wide.push(a + b); }
                    else if (op == "Subtract") { wide.push(a - b); }
                    else if (op == "Multiply") { wide.push(a * b); }
                    else { return -1001; }
                } else if ((op == "Equal" && a == b) || (op == "NotEqual" && a != b) ||
                    (op == "Less" && a < b) || (op == "Greater" && a > b) ||
                    (op == "LessEqual" && a <= b) || (op == "GreaterEqual" && a >= b)) { v = 1; }
            }
            else if (op == "Add") { v = x + y; }
            else if (op == "Subtract") { v = x - y; }
            else if (op == "Multiply") { v = x * y; }
            else if (op == "Less") { if (x < y) { v = 1; } }
            else if (op == "Greater") { if (x > y) { v = 1; } }
            else if (op == "Equal") { if (x == y) { v = 1; } }
            else if (op == "NotEqual") { if (x != y) { v = 1; } }
            else if (op == "LessEqual") { if (x <= y) { v = 1; } }
            else if (op == "GreaterEqual") { if (x >= y) { v = 1; } }
            else { return -1001; }
            values.set(i, v);
        }
        let term = f.blocks.getOr(block, jump(noStore(), -1));
        let result = values.getOr(term.operand, -1002);
        if (term.op == "return") { return result; }
        pred = block;
        block = term.first;
        if (term.op == "branch" && result == 0) { block = term.second; }
    }
    return -1003;
}
