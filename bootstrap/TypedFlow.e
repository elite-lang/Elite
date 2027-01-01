import compiler.ir.lowering;
import compiler.ir.flow;
import compiler.analysis;
import library.compiler.ir;
import compiler.ir.bridge;

func score(x: Int) -> Int {
    let y = x * 2;
    if (x < 10) { y = y + 2; }
    else { y = y - 2; }
    return y;
}

func sum(n: Int) -> Int {
    let total = 0;
    for (let i = 0; i < n; i++) { total = total + i; }
    return total;
}

func work(x: Int) -> Int {
    let y = x;
    { defer y = y * 2; defer y = y + 1; }
    defer y = 0;
    return y;
}

func guard(x: Int) -> Bool { return x > 0 && x < 10; }
func invoke() -> Int { return score(22); }

// Independent one-argument interpreter for these fixtures. Read all phis
// from the predecessor snapshot before evaluating the rest of a block.
func execute(f: ScalarFlow, arg: Int) -> Int {
    let values = makeFlowQueue();
    for (let i = 0; i < f.code.size(); i++) { values.push(0); }
    let block = 0;
    let pred = -1;
    for (let fuel = 0; fuel < 100; fuel++) {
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

func main() -> Int {
    let projected = projectFlow(irOf(score));
    let f = scalarFlow();
    let check = lowerScalar(projected.text, f);
    if (!check.ok || check.reachable != 4 || f.locations.size() != f.code.size()) { return 1; }
    let ret = f.blocks.getOr(3, jump(noStore(), -1));
    let phi = f.code.getOr(ret.operand, intValue(-1, 0));
    if (phi.op != "phi" || phi.inputs.size() != 2 || f.locations.getOr(ret.operand, FlowLocation(0, 0)).line == 0) {
        return 2;
    }
    let loopProjection = projectFlow(irOf(sum));
    let counted = scalarFlow();
    if (!lowerScalar(loopProjection.text, counted).ok) { return 3; }
    let logic = projectFlow(irOf(guard));
    let short = scalarFlow();
    if (!lowerScalar(logic.text, short).ok || short.blocks.size() != 4) { return 4; }
    if (lowerScalar("Int 0 1 1\nread 99 2 1\nreturn 0 2 1\n", scalarFlow()).ok) { return 5; }
    let fn = irFunction(irOf(invoke));
    let folded = foldIRInt(irReturnValue(irStatement(irBody(fn), 0)));
    if (folded.value != invoke()) { return 6; }
    let deferred = projectFlow(irOf(work));
    let cleaned = scalarFlow();
    if (!lowerScalar(deferred.text, cleaned).ok) { return 10; }
    for (let x = 0; x <= 12; x++) {
        if (execute(cleaned, x) != work(x)) { return 11; }
        if (execute(f, x) != score(x)) { return 7; }
        if (execute(counted, x) != sum(x)) { return 8; }
        if ((execute(short, x) == 1) != guard(x)) { return 9; }
    }
    return 0;
}
