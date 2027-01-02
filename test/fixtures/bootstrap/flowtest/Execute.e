import compiler.ir.ssa.Scalar;
import compiler.ir.flow;
import compiler.analysis.dataflow;

// Handles are indices into one execution-owned arena. No environment borrows
// registers from a returning frame. Escaping snapshots move to the caller.
struct Environment { let target: Int; let captures: FlowQueue; }
specialize Environments = std.Vector(Environment);

// Packed results are immutable snapshots. All frames in one test share
// the same index space so a returned value survives its callee.
specialize WideValues = std.Vector(Int64);
specialize FloatValues = std.Vector(Float);
specialize PackedResults = std.Vector(FlowQueue);

union SingleBits { real: Float32; raw: Int; }
union DoubleBits { real: Float; raw: Int64; }

@private func parseFloat(text: String) -> Float {
    let sign = 1.0;
    let i = 0;
    if (len(text) > 0 && Int(text[0]) == 45) { sign = -1.0; i = 1; }
    let value = 0.0;
    let scale = 0.1;
    let fraction = false;
    while (i < len(text)) {
        let c = Int(text[i]);
        if (c == 46) { fraction = true; }
        else if (c >= 48 && c <= 57) {
            let digit = Float(c - 48);
            if (fraction) { value = value + digit * scale; scale = scale * 0.1; }
            else { value = value * 10.0 + digit; }
        }
        i++;
    }
    return sign * value;
}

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

// Array handles and integer values share a representation. Consult the
// lifted signature before treating a captured number as a live array.
@private func heldByClosure(program: ScalarProgram, heap: Environments, handle: Int) -> Bool {
    for (let i = 0; i < heap.size(); i++) {
        let env = heap.getOr(i, Environment(-1, makeFlowQueue()));
        let index = signatureIndex(program.signatures, env.target);
        let sig = program.signatures.getOr(index, ScalarSignature(-1, "", makeSlotTypes()));
        for (let j = 0; j < env.captures.size(); j++) {
            if (sig.parameters.getOr(j, "") == "Array" && env.captures.getOr(j, -1) == handle) { return true; }
        }
    }
    return false;
}

// Read all phis from the predecessor snapshot before executing a block.
func execute(f: ScalarFlow, arg: Int) -> Int {
    let args = makeFlowQueue();
    args.push(arg);
    let fuel = makeFlowQueue();
    fuel.push(300);
    return runBody(scalarProgram(), f, args, fuel, 0, makeEnvironments(), makePackedResults(), makeFlowQueue(), makeWideValues(), makeFloatValues());
}

func executeProgram(program: ScalarProgram, index: Int, args: FlowQueue) -> Int {
    let fuel = makeFlowQueue();
    fuel.push(10000);
    let entry = program.bodies.getOr(index, scalarFlow());
    let session = ScalarProgram(program.signatures, program.bodies, program.literals.clone(), program.externals);
    return runBody(session, entry, args, fuel, 0, makeEnvironments(), makePackedResults(), makeFlowQueue(), makeWideValues(), makeFloatValues());
}

@private func runBody(program: ScalarProgram, f: ScalarFlow, args: FlowQueue, fuel: FlowQueue, depth: Int, heap: Environments, results: PackedResults, memory: FlowQueue, wide: WideValues, floats: FloatValues) -> Int {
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
            let lhs = f.code.getOr(inst.left, intValue(-1, 0));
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
                    if (op == "ArrayFree") {
                        if (!heldByClosure(program, heap, a)) { cells.clear(); }
                    }
                    else if (b < 0 || b >= cells.size()) { return -1010; }
                    else if (op == "ArrayStore" || op == "ArrayReplace") {
                        v = values.getOr(inst.arguments.getOr(2, -1), -1);
                        cells.set(b, v);
                    } else { v = cells.getOr(b, -1); }
                }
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
                    v = runBody(program, callee, actuals, fuel, depth + 1, heap, results, memory, wide, floats);
                    // Immutable captures can only refer to older handles. A returned
                    // closure needs at most the prefix through its own snapshot.
                    if (inst.kind != "Int" && inst.kind != "Bool" && tupleWidth(inst.kind) == 0 && v >= keep) { keep = v + 1; }
                    while (heap.size() > keep) { heap.removeAt(heap.size() - 1); }
                }
            } else if (op == "parameter") { v = args.getOr(inst.left, -1007); }
            else if (op == "int" || op == "bool" || op == "string") { v = inst.left; }
            else if (op == "null") { v = -1; }
            else if (op == "Length") { v = len(program.literals.getOr(x, "")); }
            else if (op == "ByteAt") {
                let text = program.literals.getOr(x, "");
                if (y < 0 || y >= len(text)) { return -1010; }
                v = Int(text[y]);
            } else if (op == "Concat") {
                v = program.literals.size();
                program.literals.push(program.literals.getOr(x, "") + program.literals.getOr(y, ""));
            } else if (op == "Slice") {
                let src = program.literals.getOr(values.getOr(inst.arguments.getOr(0, -1), -1), "");
                let lo = values.getOr(inst.arguments.getOr(1, -1), -1);
                let hi = values.getOr(inst.arguments.getOr(2, -1), -1);
                if (lo < 0 || lo > hi || hi > len(src)) { return -1008; }
                v = program.literals.size();
                program.literals.push(src[lo:hi]);
            } else if (lhs.kind == "String" && (op == "Equal" || op == "NotEqual" ||
                        op == "Less" || op == "LessEqual" || op == "Greater" || op == "GreaterEqual")) {
                let l = program.literals.getOr(x, "");
                let r = program.literals.getOr(y, "");
                if ((op == "Equal" && l == r) || (op == "NotEqual" && l != r) ||
                    (op == "Less" && l < r) || (op == "LessEqual" && l <= r) ||
                    (op == "Greater" && l > r) || (op == "GreaterEqual" && l >= r)) { v = 1; }
            }
            else if (op == "Truncate") { v = Int(wide.getOr(x, Int64(0))); }
            else if (op == "ZeroExtend") { v = wide.size(); wide.push(Int64(UInt32(x))); }
            else if (op == "PackSingle") {
                let bits = SingleBits(real: Float32(floats.getOr(x, 0.0)));
                v = bits.raw;
            } else if (op == "UnpackSingle") {
                let bits = SingleBits(raw: x);
                v = floats.size();
                floats.push(Float(bits.real));
            } else if (op == "SignedToReal" || op == "UnsignedToReal") {
                let n = Int64(x);
                if (lhs.kind == "Int64") { n = wide.getOr(x, Int64(0)); }
                else if (op == "UnsignedToReal") { n = Int64(UInt32(x)); }
                v = floats.size();
                if (op == "UnsignedToReal") { floats.push(Float(UInt64(n))); }
                else { floats.push(Float(n)); }
            } else if (op == "RealToSigned" || op == "RealToUnsigned") {
                let n = floats.getOr(x, 0.0);
                if (inst.kind == "Int64") {
                    v = wide.size();
                    if (op == "RealToUnsigned") { wide.push(Int64(UInt64(n))); }
                    else { wide.push(Int64(n)); }
                } else if (op == "RealToUnsigned") { v = Int(UInt32(n)); }
                else { v = Int(n); }
            } else if (op == "int64" || op == "Extend") {
                v = wide.size();
                if (op == "Extend") { wide.push(Int64(x)); }
                else { wide.push(wideLiteral(inst)); }
            } else if (op == "double") {
                v = floats.size();
                floats.push(parseFloat(program.literals.getOr(inst.left, "0.0")));
            } else if (op == "floatLo" || op == "floatHi" || op == "FloatLow" || op == "FloatHigh") {
                let bits = DoubleBits(real: floats.getOr(x, 0.0));
                if (op == "floatLo" || op == "FloatLow") { v = Int(bits.raw); }
                else { v = Int(UInt64(bits.raw) >> UInt64(32)); }
            } else if (op == "joinFloat" || op == "FloatJoin") {
                let raw = Int64(UInt32(x)) + (Int64(UInt32(y)) << Int64(32));
                v = floats.size();
                floats.push(DoubleBits(raw: raw).real);
            } else if (lhs.kind == "Float") {
                let a = floats.getOr(x, 0.0);
                let b = floats.getOr(y, 0.0);
                if (op == "Negate") {
                    v = floats.size();
                    floats.push(-a);
                } else if (inst.kind == "Float") {
                    v = floats.size();
                    if (op == "Add") { floats.push(a + b); }
                    else if (op == "Subtract") { floats.push(a - b); }
                    else if (op == "Multiply") { floats.push(a * b); }
                    else if (op == "Divide") { floats.push(a / b); }
                    else { return -1001; }
                } else if ((op == "Equal" && a == b) || (op == "NotEqual" && a != b) ||
                    (op == "Less" && a < b) || (op == "Greater" && a > b) ||
                    (op == "LessEqual" && a <= b) || (op == "GreaterEqual" && a >= b)) { v = 1; }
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
        if (term.op == "trap") { return -1008; }
        if (term.op == "return") {
            while (memory.size() > frame) { memory.removeAt(memory.size() - 1); }
            if (term.operand < 0) { return 0; }
            return result;
        }
        pred = block;
        block = term.first;
        if (term.op == "branch" && result == 0) { block = term.second; }
    }
    return -1003;
}
