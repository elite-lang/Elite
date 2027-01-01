import compiler.ir.lowering;
import compiler.ir.flow;
import compiler.analysis;

// Handles are indices into one execution-owned arena. No environment borrows
// registers from a returning frame. Escaping snapshots move to the caller.
struct Environment { let target: Int; let captures: FlowQueue; }
specialize Environments = std.Vector(Environment);

// Packed results are immutable snapshots. All frames in one test share
// the same index space so a returned value survives its callee.
specialize PackedResults = std.Vector(FlowQueue);

// Read all phis from the predecessor snapshot before executing a block.
func execute(f: ScalarFlow, arg: Int) -> Int {
    let args = makeFlowQueue();
    args.push(arg);
    let fuel = makeFlowQueue();
    fuel.push(300);
    return runBody(scalarProgram(), f, args, fuel, 0, makeEnvironments(), makePackedResults(), makeFlowQueue());
}

func executeProgram(program: ScalarProgram, index: Int, args: FlowQueue) -> Int {
    let fuel = makeFlowQueue();
    fuel.push(1000);
    let entry = program.bodies.getOr(index, scalarFlow());
    return runBody(program, entry, args, fuel, 0, makeEnvironments(), makePackedResults(), makeFlowQueue());
}

@private func runBody(program: ScalarProgram, f: ScalarFlow, args: FlowQueue, fuel: FlowQueue, depth: Int, heap: Environments, results: PackedResults, memory: FlowQueue) -> Int {
    if (depth > 64) { return -1004; }
    let values = makeFlowQueue();
    let frame = memory.size();
    for (let i = 0; i < f.code.size(); i++) {
        let inst = f.code.getOr(i, intValue(-1, 0));
        if (inst.op == "Alloca") {
            values.push(memory.size());
            for (let j = 1; j < len(inst.kind); j++) { memory.push(0); }
        } else { values.push(0); }
    }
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
            let v = 0;
            if (op == "Alloca") { continue; }
            if (op == "FieldGEP") { v = x + inst.right; }
            else if (op == "GEP") { v = x + y * (len(inst.kind) - 1); }
            else if (op == "BackGEP") { v = x - y * (len(inst.kind) - 1); }
            else if (op == "Distance") {
                let base = f.code.getOr(inst.left, intValue(-1, 0));
                v = (x - y) / (len(base.kind) - 1);
            } else if (op == "Load" || op == "Store") {
                if (x < 0 || x >= memory.size()) { return -1008; }
                if (op == "Load") { v = memory.getOr(x, 0); }
                else { memory.set(x, y); }
            } else if (op == "phi") {
                let found = false;
                for (let j = 0; j < inst.inputs.size(); j++) {
                    let edge = inst.inputs.getOr(j, PhiInput(-1, -1));
                    if (edge.predecessor == pred) {
                        v = incoming.getOr(edge.value, 0);
                        found = true;
                    }
                }
                if (!found) { return -1000; }
            } else if (op == "Pack") {
                let fields = makeFlowQueue();
                for (let j = 0; j < inst.arguments.size(); j++) {
                    fields.push(values.getOr(inst.arguments.getOr(j, -1), -1008));
                }
                v = results.size();
                results.push(fields);
            } else if (op == "Extract") {
                let fields = results.getOr(x, makeFlowQueue());
                v = fields.getOr(inst.right, -1009);
            } else if (op == "DirectCall" || op == "Closure" || op == "IndirectCall") {
                let target = inst.left;
                let actuals = makeFlowQueue();
                if (op == "IndirectCall") {
                    let env = heap.getOr(x, Environment(-1, makeFlowQueue()));
                    target = env.target;
                    actuals = env.captures.clone();
                }
                for (let j = 0; j < inst.arguments.size(); j++) {
                    actuals.push(values.getOr(inst.arguments.getOr(j, -1), -1006));
                }
                if (op == "Closure") {
                    v = heap.size();
                    if (!heap.push(Environment(target, actuals))) { return -1008; }
                } else {
                    let index = signatureIndex(program.signatures, target);
                    if (index < 0) { return -1005; }
                    let callee = program.bodies.getOr(index, scalarFlow());
                    let keep = heap.size();
                    v = runBody(program, callee, actuals, fuel, depth + 1, heap, results, memory);
                    // Immutable captures can only refer to older handles. A returned
                    // closure needs at most the prefix through its own snapshot.
                    if (inst.kind != "Int" && inst.kind != "Bool" && tupleWidth(inst.kind) == 0 && v >= keep) { keep = v + 1; }
                    while (heap.size() > keep) { heap.removeAt(heap.size() - 1); }
                }
            } else if (op == "parameter") { v = args.getOr(inst.left, -1007); }
            else if (op == "int" || op == "bool") { v = inst.left; }
            else if (op == "Add") { v = x + y; }
            else if (op == "Subtract") { v = x - y; }
            else if (op == "Multiply") { v = x * y; }
            else if (op == "Negate") { v = -x; }
            else if (op == "Not") { if (x == 0) { v = 1; } }
            else if (op == "Complement") { v = ~x; }
            else if (op == "Divide" || op == "Remainder") {
                if (y == 0 || (x == (-2147483647 - 1) && y == -1)) { return -1008; }
                if (op == "Divide") { v = x / y; }
                else { v = x % y; }
            }
            else if (op == "BitAnd") { v = x & y; }
            else if (op == "BitOr") { v = x | y; }
            else if (op == "BitXor") { v = x ^ y; }
            else if (op == "ShiftLeft" || op == "ShiftRight") {
                if (y < 0 || y >= 32) { return -1008; }
                if (op == "ShiftLeft") { v = x << y; }
                else { v = x >> y; }
            }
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
        if (term.op == "return") {
            while (memory.size() > frame) { memory.removeAt(memory.size() - 1); }
            return result;
        }
        pred = block;
        block = term.first;
        if (term.op == "branch" && result == 0) { block = term.second; }
    }
    return -1003;
}
