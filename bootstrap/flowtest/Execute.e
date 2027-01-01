import compiler.ir.lowering;
import compiler.ir.flow;
import compiler.analysis;

// Packed results are immutable snapshots. All frames in one test share
// the same index space so a returned value survives its callee.
specialize PackedResults = std.Vector(FlowQueue);

// Handles index a shared store so aliases and rows survive calls.
@private func allocateCells(store: PackedResults, n: Int, rank: Int) -> Int {
    if (n < 0 || rank < 1 || n > 1000000 || rank > 1024) { return -1010; }
    let cells = makeFlowQueue();
    cells.push(n);
    for (let i = 0; i < rank + n; i++) { cells.push(0); }
    let handle = store.size();
    store.push(cells);
    return handle;
}

// Read all phis from the predecessor snapshot before executing a block.
func execute(f: ScalarFlow, arg: Int) -> Int {
    let args = makeFlowQueue();
    args.push(arg);
    let fuel = makeFlowQueue();
    fuel.push(300);
    return runBody(scalarProgram(), f, args, fuel, 0, makePackedResults());
}

func executeProgram(program: ScalarProgram, index: Int, args: FlowQueue) -> Int {
    let fuel = makeFlowQueue();
    fuel.push(1000);
    let entry = program.bodies.getOr(index, scalarFlow());
    return runBody(program, entry, args, fuel, 0, makePackedResults());
}

@private func runBody(program: ScalarProgram, f: ScalarFlow, args: FlowQueue, fuel: FlowQueue, depth: Int, results: PackedResults) -> Int {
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
            } else if (arraySignature(op) != "") {
                let a = values.getOr(inst.arguments.getOr(0, -1), -1);
                let b = values.getOr(inst.arguments.getOr(1, -1), -1);
                if (op == "ArrayCheck") {
                    if (a < 0 || a >= b) { return -1010; }
                    v = a;
                } else if (op == "ArrayProduct") {
                    if (b < 0 || Int64(a) * Int64(b) > Int64(2147483647)) { return -1010; }
                    v = a * b;
                } else if (op == "ArrayAlloc") {
                    v = allocateCells(results, a, b);
                    if (v < 0) { return v; }
                } else if (op == "ArrayRows") {
                    v = allocateCells(results, a, 1);
                    if (v < 0 || b < 0) { return -1010; }
                    let rows = results.getOr(v, makeFlowQueue());
                    rows.set(1, a);
                    for (let j = 0; j < a; j++) {
                        let handle = allocateCells(results, b, 1);
                        if (handle < 0) { return handle; }
                        let row = results.getOr(handle, makeFlowQueue());
                        row.set(1, b);
                        rows.set(j + 2, handle);
                    }
                } else {
                    let cells = results.getOr(a, makeFlowQueue());
                    if (cells.size() == 0) { return -1010; }
                    if (op == "ArrayFree") { cells.clear(); }
                    else if (b < 0 || b >= cells.size()) { return -1010; }
                    else if (op == "ArrayStore" || op == "ArrayReplace") {
                        v = values.getOr(inst.arguments.getOr(2, -1), -1);
                        cells.set(b, v);
                    } else { v = cells.getOr(b, -1); }
                }
            } else if (op == "DirectCall") {
                let index = signatureIndex(program.signatures, inst.left);
                if (index < 0) { return -1005; }
                let callee = program.bodies.getOr(index, scalarFlow());
                let actuals = makeFlowQueue();
                for (let j = 0; j < inst.arguments.size(); j++) {
                    actuals.push(values.getOr(inst.arguments.getOr(j, -1), -1006));
                }
                v = runBody(program, callee, actuals, fuel, depth + 1, results);
            } else if (op == "parameter") { v = args.getOr(inst.left, -1007); }
            else if (op == "int" || op == "bool") { v = inst.left; }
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
