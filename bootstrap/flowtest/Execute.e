import compiler.ir.lowering;
import compiler.ir.flow;
import compiler.analysis;

// Independent one-argument interpreter for these fixtures. Read all phis
// from the predecessor snapshot before evaluating the rest of a block.
func execute(f: ScalarFlow, arg: Int) -> Int {
    let values = makeFlowQueue();
    for (let i = 0; i < f.code.size(); i++) { values.push(0); }
    let block = 0;
    let pred = -1;
    for (let fuel = 0; fuel < 300; fuel++) {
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
            } else if (op == "parameter") { v = arg; }
            else if (op == "int" || op == "bool") { v = inst.left; }
            else if (op == "Add") { v = x + y; }
            else if (op == "Subtract") { v = x - y; }
            else if (op == "Multiply") { v = x * y; }
            else if (op == "Less") { if (x < y) { v = 1; } }
            else if (op == "Greater") { if (x > y) { v = 1; } }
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
