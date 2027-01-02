import std.bitset;
import compiler.ir.flow;
import compiler.analysis.dataflow;
import std.strings;

// One projection describes one function. Binding IDs are shared within a
// compilation. Value IDs index both code and locations.
struct FlowLocation { let line: Int; let column: Int; }
specialize FlowLocations = std.SharedVector(FlowLocation);
struct ScalarFlow {
    let blocks: FlowBlocks;
    let code: Instructions;
    let locations: FlowLocations;
}
func scalarFlow() -> ScalarFlow {
    return ScalarFlow(makeFlowBlocks(), makeInstructions(), makeFlowLocations());
}

struct Event { let op: String; let arg: Int; let high: Int; let at: FlowLocation; }
specialize Events = std.SharedVector(Event);
@private func missing() -> Event { return Event("", -1, 0, FlowLocation(0, 0)); }

@private func decode(text: String, events: Events) -> Bool {
    let bytes = view(text);
    let i = 0;
    while (i < bytes.size()) {
        let a = bytes.find(" ", i);
        if (a <= i) { return false; }
        let b = bytes.find(" ", a + 1);
        if (b < 0) { return false; }
        let c = bytes.find(" ", b + 1);
        if (c < 0) { return false; }
        let d = bytes.find("\n", c + 1);
        if (d < 0) { return false; }
        let arg = parseInt(bytes[a + 1:b]);
        let line = parseInt(bytes[b + 1:c]);
        let column = parseInt(bytes[c + 1:d]);
        if (!arg.ok || !line.ok || !column.ok || line.value < 0 || column.value < 0) { return false; }
        let op = toString(bytes[i:a]);
        if (!events.push(Event(op, arg.value, 0, FlowLocation(line.value, column.value)))) { return false; }
        i = d + 1;
    }
    return events.size() > 0;
}

struct Register { let symbol: Int; let value: Int; }
specialize Registers = std.SharedVector(Register);
struct State { let locals: Registers; let stack: FlowQueue; let returns: Edges; }
@private func snapshot(s: State) -> State { return State(s.locals.clone(), s.stack.clone(), s.returns); }
@private func lookup(s: State, symbol: Int) -> Int {
    for (let i = 0; i < s.locals.size(); i++) {
        if (s.locals.getOr(i, Register(-1, -1)).symbol == symbol) { return i; }
    }
    return -1;
}
@private func popValue(s: State) -> Int {
    let last = s.stack.size() - 1;
    if (last < 0) { return -1; }
    let value = s.stack.getOr(last, -1);
    s.stack.removeAt(last);
    return value;
}
@private func emitValue(f: ScalarFlow, inst: Instruction, at: FlowLocation) -> Int {
    let id = f.code.size();
    if (!f.code.push(inst) || !f.locations.push(at)) { return -1; }
    return id;
}
@private func valueType(f: ScalarFlow, id: Int) -> String {
    let inst = f.code.getOr(id, intValue(-1, 0));
    return inst.kind;
}

@private func emitEvent(f: ScalarFlow, s: State, block: Int, e: Event) -> Bool {
    if (startsWith(e.op, "heap*")) {
        let bytes = popValue(s);
        if (bytes < 0) { return false; }
        let ty = e.op[4:len(e.op)];
        let ref = emitValue(f, binaryValue(block, "HeapAlloc", ty, bytes, -1), e.at);
        return ref >= 0 && s.stack.push(ref);
    }
    if (e.op == "HeapFree") {
        let ptr = popValue(s);
        if (ptr < 0) { return false; }
        return emitValue(f, binaryValue(block, "HeapFree", "Void", ptr, -1), e.at) >= 0;
    }
    if (startsWith(e.op, "alloc*") || startsWith(e.op, "field*")) {
        let op = "Alloca";
        let base = -1;
        if (startsWith(e.op, "field*")) {
            op = "FieldGEP";
            base = popValue(s);
            if (base < 0) { return false; }
        }
        let ty = e.op[5:len(e.op)];
        let ref = emitValue(f, binaryValue(block, op, ty, base, e.arg), e.at);
        return ref >= 0 && s.stack.push(ref);
    }
    if (e.op == "Load" || startsWith(e.op, "Load*") || e.op == "Store") {
        let ptr = popValue(s);
        if (ptr < 0) { return false; }
        if (e.op == "Store") {
            let input = popValue(s);
            return input >= 0 && emitValue(f, binaryValue(block, "Store", "Void", ptr, input), e.at) >= 0;
        }
        let ty = "Int";
        if (startsWith(e.op, "Load*")) { ty = e.op[4:len(e.op)]; }
        else if (valueType(f, ptr) == "*B") { ty = "Bool"; }
        let result = emitValue(f, binaryValue(block, "Load", ty, ptr, -1), e.at);
        return result >= 0 && s.stack.push(result);
    }
    if (e.op == "read" || e.op == "write" || startsWith(e.op, "param")) {
        if (e.arg < 0) { return false; }
        let index = lookup(s, e.arg);
        let prior = s.locals.getOr(index, Register(-1, -1));
        if (e.op == "read") {
            if (index < 0) { return false; }
            return s.stack.push(prior.value);
        }
        if (e.op == "write") {
            let id = popValue(s);
            if (id < 0) { return false; }
            if (index < 0) { return s.locals.push(Register(e.arg, id)); }
            if (valueType(f, prior.value) != valueType(f, id)) { return false; }
            return s.locals.set(index, Register(e.arg, id));
        }
        if (index >= 0 || block != 0 || s.locals.size() != f.code.size()) { return false; }
        let ty = e.op[5:len(e.op)];
        let param = Instruction(0, "parameter", ty, s.locals.size(), -1, makePhiInputs(), makeCallArguments());
        let id = emitValue(f, param, e.at);
        return id >= 0 && s.locals.push(Register(e.arg, id));
    }
    let spec = arraySignature(e.op);
    if (spec != "") {
        let args = makeCallArguments();
        let start = s.stack.size() - len(spec) + 1;
        if (start < 0) { return false; }
        for (let i = start; i < s.stack.size(); i++) {
            if (!args.push(s.stack.getOr(i, -1))) { return false; }
        }
        while (s.stack.size() > start) { popValue(s); }
        let op = Instruction(block, e.op, arrayKind(spec, 0), -1, -1, makePhiInputs(), args);
        let result = emitValue(f, op, e.at);
        return result >= 0 && s.stack.push(result);
    }
    if (e.op == "discard") { return popValue(s) >= 0; }
    if (e.op == "FloatSplit" || e.op == "FloatToInt") {
        let input = popValue(s);
        if (input < 0) { return false; }
        if (e.op == "FloatToInt") {
            return s.stack.push(emitValue(f, binaryValue(block, e.op, "Int", input, -1), e.at));
        }
        let low = emitValue(f, binaryValue(block, "FloatLow", "Int", input, -1), e.at);
        let high = emitValue(f, binaryValue(block, "FloatHigh", "Int", input, -1), e.at);
        return low >= 0 && high >= 0 && s.stack.push(low) && s.stack.push(high);
    }
    let inst = intValue(block, e.arg);
    if (e.op == "int64") {
        inst = binaryValue(block, "int64", "Int64", e.arg, e.high);
    } else if (e.op == "double") {
        inst = binaryValue(block, "double", "Float", e.arg, -1);
    } else if (e.op == "Truncate") {
        inst = binaryValue(block, "Truncate", "Int", popValue(s), -1);
    } else if (e.op == "Extend" || e.op == "ZeroExtend") {
        inst = binaryValue(block, e.op, "Int64", popValue(s), -1);
    } else if (e.op == "SignedToReal" || e.op == "UnsignedToReal" || e.op == "UnpackSingle") {
        inst = binaryValue(block, e.op, "Float", popValue(s), -1);
    } else if (e.op == "RealToSigned" || e.op == "RealToUnsigned" || e.op == "PackSingle") {
        let dest = "Int";
        if (e.arg == 64) { dest = "Int64"; }
        inst = binaryValue(block, e.op, dest, popValue(s), -1);
    } else if (e.op == "Count") {
        inst = binaryValue(block, "Count", "Int", popValue(s), -1);
    } else if (e.op == "Strings") {
        if (e.arg < 1 || e.arg > s.stack.size()) { return false; }
        let args = makeCallArguments();
        for (let i = s.stack.size() - e.arg; i < s.stack.size(); i++) {
            if (!args.push(s.stack.getOr(i, -1))) { return false; }
        }
        for (let i = 0; i < e.arg; i++) { popValue(s); }
        inst = Instruction(block, "Strings", "[String;" + toString(e.arg) + "]", -1, -1, makePhiInputs(), args);
    } else if (e.op == "string") {
        inst = binaryValue(block, "string", "String", e.arg, -1);
    } else if (e.op == "Length") {
        inst = binaryValue(block, "Length", "Int", popValue(s), -1);
    } else if (e.op == "Slice") {
        if (e.arg != 2 && e.arg != 3) { return false; }
        let hi = -1;
        if (e.arg == 3) { hi = popValue(s); }
        let lo = popValue(s);
        let obj = popValue(s);
        if (e.arg == 2) {
            hi = emitValue(f, binaryValue(block, "Length", "Int", obj, -1), e.at);
        }
        let args = makeCallArguments();
        if (!args.push(obj) || !args.push(lo) || !args.push(hi)) { return false; }
        inst = Instruction(block, "Slice", "String", -1, -1, makePhiInputs(), args);
    } else if (e.op == "bool") {
        if (e.arg != 0 && e.arg != 1) { return false; }
        inst = boolValue(block, e.arg == 1);
    } else if (startsWith(e.op, "null") && len(e.op) > 4) {
        inst = binaryValue(block, "null", e.op[4:len(e.op)], -1, -1);
    } else if (unaryScalarType(e.op) != "") {
        let operand = popValue(s);
        if (operand < 0) { return false; }
        inst = unaryValue(block, e.op, operand);
    } else if (e.op != "int") {
        let right = popValue(s);
        let left = popValue(s);
        if (left < 0 || right < 0) { return false; }
        let kind = "Bool";
        if (e.op == "Concat" || e.op == "Index") { kind = "String"; }
        if (integerBinary(e.op)) { kind = valueType(f, left); }
        if (e.op == "Distance" || e.op == "ByteAt") { kind = "Int"; }
        if (e.op == "PointerDiff") { kind = "Int64"; }
        if (e.op == "ArrayAddress") { kind = "*I"; }
        if (e.op == "FloatJoin" || e.op == "FloatAdd" || e.op == "FloatSubtract" ||
            e.op == "FloatMultiply" || e.op == "FloatDivide") { kind = "Float"; }
        if (e.op == "OffsetFirst") { let swap = left; left = right; right = swap; }
        if (e.op == "Advance" || e.op == "OffsetFirst" || e.op == "Retreat") {
            let op = "GEP";
            if (e.op == "Retreat") { op = "BackGEP"; }
            inst = binaryValue(block, op, valueType(f, left), left, right);
        } else { inst = binaryValue(block, e.op, kind, left, right); }
    }
    let value = emitValue(f, inst, e.at);
    return value >= 0 && s.stack.push(value);
}

// A returned arm has no edge to the join. Scope-local declarations never
// escape an arm. Only bindings visible at the split and expression results join.
struct Exit { let block: Int; let next: Int; }
@private func failure() -> Exit { return Exit(-2, -1); }
@private func newBlock(f: ScalarFlow) -> Int {
    if (!f.blocks.push(jump(noStore(), -1))) { return -1; }
    return f.blocks.size() - 1;
}
@private func mergeValue(f: ScalarFlow, at: FlowLocation, join: Int, a: Int, x: Int, b: Int, y: Int) -> Int {
    if (a < 0) { return y; }
    if (b < 0 || x == y) { return x; }
    if (x < 0 || y < 0) { return -1; }
    return emitValue(f, phiValue(join, valueType(f, x), a, x, b, y), at);
}
@private func splitFlow(f: ScalarFlow, events: Events, i: Int, block: Int, s: State, depth: Int, paths: LoopTargets) -> Exit {
    let condition = popValue(s);
    if (condition < 0) { return failure(); }
    let yes = newBlock(f);
    let no = newBlock(f);
    if (yes < 0 || no < 0 || !f.blocks.set(block, branchValue(condition, yes, no))) { return failure(); }
    let left = snapshot(s);
    let right = snapshot(s);
    let a = region(f, events, i + 1, yes, left, depth + 1, paths);
    if (a.next < 0 || events.getOr(a.next, missing()).op != "else") { return failure(); }
    let b = region(f, events, a.next + 1, no, right, depth + 1, paths);
    if (b.next < 0 || events.getOr(b.next, missing()).op != "end") { return failure(); }
    if (a.block < 0 && b.block < 0) { return Exit(-1, b.next + 1); }
    let join = newBlock(f);
    if (join < 0) { return failure(); }
    if (a.block >= 0) { f.blocks.set(a.block, jump(noStore(), join)); }
    if (b.block >= 0) { f.blocks.set(b.block, jump(noStore(), join)); }
    let at = events.getOr(i, missing()).at;
    for (let j = 0; j < s.locals.size(); j++) {
        let x = left.locals.getOr(j, Register(-1, -1));
        let y = right.locals.getOr(j, Register(-1, -1));
        let id = mergeValue(f, at, join, a.block, x.value, b.block, y.value);
        if (id < 0 || !s.locals.set(j, Register(x.symbol, id))) { return failure(); }
    }
    let height = left.stack.size();
    if (a.block < 0) { height = right.stack.size(); }
    if (b.block >= 0 && height != right.stack.size()) { return failure(); }
    s.stack.clear();
    for (let k = 0; k < height; k++) {
        let id = mergeValue(f, at, join, a.block, left.stack.getOr(k, -1), b.block, right.stack.getOr(k, -1));
        if (id < 0 || !s.stack.push(id)) { return failure(); }
    }
    return Exit(join, b.next + 1);
}

// Each transfer captures the definitions after its own exit cleanups.
// Only locals visible before the loop can escape its body.
struct Incoming { let block: Int; let locals: Registers; }
specialize Edges = std.SharedVector(Incoming);
struct LoopTargets { let label: Int; let repeats: Edges; let leaves: Edges; }

@private func targets(label: Int) -> LoopTargets {
    return LoopTargets(label, makeEdges(), makeEdges());
}

@private func capture(edges: Edges, block: Int, state: State) -> Bool {
    return state.stack.size() == 0 && edges.push(Incoming(block, state.locals.clone()));
}

// All incoming blocks have an unset terminator. Reuse the sole predecessor
// or merge all distinct definitions at the start of a new block.
@private func joinEdges(f: ScalarFlow, edges: Edges, state: State, at: FlowLocation) -> Int {
    if (edges.size() == 0) { return -1; }
    let missingEdge = Incoming(-1, makeRegisters());
    let first = edges.getOr(0, missingEdge);
    let join = first.block;
    if (edges.size() > 1) {
        join = newBlock(f);
        if (join < 0) { return -2; }
        for (let k = 0; k < edges.size(); k++) {
            let edge = edges.getOr(k, missingEdge);
            if (!f.blocks.set(edge.block, jump(noStore(), join))) { return -2; }
        }
    }
    for (let j = 0; j < state.locals.size(); j++) {
        let x = first.locals.getOr(j, Register(-1, -1));
        let id = x.value;
        let inputs = makePhiInputs();
        let changed = false;
        for (let k = 0; k < edges.size(); k++) {
            let edge = edges.getOr(k, missingEdge);
            let y = edge.locals.getOr(j, Register(-1, -1));
            if (y.symbol != x.symbol || !inputs.push(PhiInput(edge.block, y.value))) { return -2; }
            if (y.value != x.value) { changed = true; }
        }
        if (changed) { id = emitValue(f, phiInputsValue(join, valueType(f, id), inputs), at); }
        if (id < 0 || !state.locals.set(j, Register(x.symbol, id))) { return -2; }
    }
    return join;
}

@private func startsLoop(op: String) -> Bool {
    return op == "While" || op == "DoWhile" || op == "DoUntil";
}

// After a return, break or continue, later events in the same region are
// unreachable. Nested if and loop markers stay inside that dead span.
@private func skipDead(events: Events, start: Int) -> Int {
    let nest = 0;
    let i = start;
    while (i < events.size()) {
        let e = events.getOr(i, missing());
        if (nest == 0 && (e.op == "else" || e.op == "end" || e.op == "body" || e.op == "step" ||
            e.op == "back" || e.op == "fallthrough" || e.op == "finish")) {
            return i;
        }
        if (e.op == "if" || startsLoop(e.op)) { nest++; }
        if ((e.op == "end" || e.op == "back") && nest > 0) { nest = nest - 1; }
        i++;
    }
    return i;
}

// Reserve loop-carried definitions before lowering the header. A loop whose
// body always transfers out has only the entry operand and no artificial latch.
@private func loopFlow(f: ScalarFlow, events: Events, i: Int, block: Int, s: State, depth: Int) -> Exit {
    let start = events.getOr(i, missing());
    if (s.stack.size() != 0 || start.arg < 0) { return failure(); }
    let header = newBlock(f);
    if (header < 0 || !f.blocks.set(block, jump(noStore(), header))) { return failure(); }
    let before = snapshot(s);
    let nesting = 1;
    let end = i + 1;
    while (end < events.size()) {
        let e = events.getOr(end, missing());
        if (startsLoop(e.op)) { nesting++; }
        if (e.op == "back") { nesting--; }
        if (nesting == 0) { break; }
        end++;
        if (e.op != "write") { continue; }
        let j = lookup(s, e.arg);
        if (j < 0) { continue; }
        let x = before.locals.getOr(j, Register(-1, -1));
        if (s.locals.getOr(j, Register(-1, -1)).value != x.value) { continue; }
        let inputs = makePhiInputs();
        if (!inputs.push(PhiInput(block, x.value))) { return failure(); }
        let id = emitValue(f, phiInputsValue(header, valueType(f, x.value), inputs), start.at);
        if (id < 0 || !s.locals.set(j, Register(x.symbol, id))) { return failure(); }
    }
    if (end >= events.size() || events.getOr(end, missing()).arg != start.arg) { return failure(); }
    let headers = snapshot(s);
    let paths = targets(start.arg);
    let post = start.op != "While";
    let body = header;
    let marker = i + 1;
    if (!post) {
        let test = region(f, events, marker, header, s, depth + 1, paths);
        if (test.block < 0 || s.stack.size() != 1) { return failure(); }
        marker = test.next;
        body = newBlock(f);
        let done = newBlock(f);
        if (body < 0 || done < 0 || !f.blocks.set(test.block, branchValue(popValue(s), body, done))) {
            return failure();
        }
        if (!capture(paths.leaves, done, s)) { return failure(); }
    }
    if (events.getOr(marker, missing()).op != "body") { return failure(); }
    let iteration = snapshot(s);
    let tail = region(f, events, marker + 1, body, iteration, depth + 1, paths);
    if (tail.next < 0 || events.getOr(tail.next, missing()).op != "step") { return failure(); }
    if (tail.block >= 0 && !capture(paths.repeats, tail.block, iteration)) { return failure(); }

    // Continue and normal fallthrough meet before the for step or post-test.
    let latch = snapshot(s);
    let step = joinEdges(f, paths.repeats, latch, start.at);
    if (step == -2) { return failure(); }
    if (step >= 0) {
        let back = region(f, events, tail.next + 1, step, latch, depth + 1, paths);
        if (back.block < 0 || back.next != end) { return failure(); }
        if (post) {
            if (latch.stack.size() != 1) { return failure(); }
            let condition = popValue(latch);
            let done = newBlock(f);
            if (done < 0 || !capture(paths.leaves, done, latch)) { return failure(); }
            let branch = branchValue(condition, header, done);
            if (start.op == "DoUntil") { branch = branchValue(condition, done, header); }
            if (!f.blocks.set(back.block, branch)) { return failure(); }
        } else if (latch.stack.size() != 0 || !f.blocks.set(back.block, jump(noStore(), header))) {
            return failure();
        }
        for (let j = 0; j < before.locals.size(); j++) {
            let x = before.locals.getOr(j, Register(-1, -1));
            let id = headers.locals.getOr(j, Register(-1, -1)).value;
            if (id == x.value) { continue; }
            let y = latch.locals.getOr(j, Register(-1, -1));
            let phi = f.code.getOr(id, intValue(-1, 0));
            if (!phi.inputs.push(PhiInput(back.block, y.value))) { return failure(); }
        }
    }
    let after = joinEdges(f, paths.leaves, s, start.at);
    if (after == -2) { return failure(); }
    return Exit(after, end + 1);
}

@private func region(f: ScalarFlow, events: Events, start: Int, entry: Int, s: State, depth: Int, paths: LoopTargets) -> Exit {
    if (depth > 128) { return failure(); }
    let i = start;
    let block = entry;
    while (i < events.size()) {
        let e = events.getOr(i, missing());
        if (e.op == "inlineEnd" || e.op == "else" || e.op == "end" || e.op == "body" || e.op == "step" || e.op == "back") { break; }
        if (e.op == "fallthrough") {
            if (block < 0) {
                while (i < events.size() && events.getOr(i, missing()).op != "finish") { i++; }
                if (i == events.size()) { return failure(); }
            }
            i++;
            continue;
        }
        if (e.op == "finish") { i++; continue; }
        if (block < 0) {
            i = skipDead(events, i);
            continue;
        }
        if (startsLoop(e.op)) {
            let loopExit = loopFlow(f, events, i, block, s, depth);
            if (loopExit.next < 0) { return failure(); }
            block = loopExit.block;
            i = loopExit.next;
            continue;
        }
        if (e.op == "if") {
            let merged = splitFlow(f, events, i, block, s, depth, paths);
            if (merged.next < 0) { return failure(); }
            block = merged.block;
            i = merged.next;
            continue;
        }
        if (e.op == "inlineBegin") {
            // Pop exactly the evaluated arguments. No caller locals, labels
            // or pending values are visible in the copied body.
            let inner = State(makeRegisters(), makeFlowQueue(), makeEdges());
            let first = s.stack.size() - e.arg;
            if (first < 0 || e.arg < 0) { return failure(); }
            for (let j = first; j < s.stack.size(); j++) { inner.stack.push(s.stack.getOr(j, -1)); }
            while (s.stack.size() > first) { popValue(s); }
            let done = region(f, events, i + 1, block, inner, depth + 1, targets(-1));
            if (done.block != -1 || done.next < 0 || events.getOr(done.next, missing()).op != "inlineEnd") { return failure(); }
            let width = events.getOr(done.next, missing()).arg;
            let result = State(makeRegisters(), makeFlowQueue(), makeEdges());
            for (let j = 0; j < width; j++) { result.locals.push(Register(j, -1)); }
            block = joinEdges(f, inner.returns, result, e.at);
            if (block < 0) { return failure(); }
            for (let j = 0; j < width; j++) {
                let item = result.locals.getOr(j, Register(-1, -1));
                if (item.value < 0 || !s.stack.push(item.value)) { return failure(); }
            }
            i = done.next + 1;
            continue;
        }
        if (e.op == "inlineReturn") {
            if (s.stack.size() != e.arg) { return failure(); }
            let values = makeRegisters();
            for (let j = 0; j < e.arg; j++) { values.push(Register(j, s.stack.getOr(j, -1))); }
            if (!s.returns.push(Incoming(block, values))) { return failure(); }
            block = -1;
            i++;
            continue;
        }
        if (e.op == "arity") {
            let call = events.getOr(i + 1, missing());
            let op = "DirectCall";
            let prefix = 4;
            if (startsWith(call.op, "closure")) { op = "Closure"; prefix = 7; }
            else if (startsWith(call.op, "indirect")) { op = "IndirectCall"; prefix = 8; }
            else if (!startsWith(call.op, "call")) { return failure(); }
            if (e.arg < 0 || e.arg > s.stack.size() || call.arg < 0) { return failure(); }
            // Nested calls consume only the top arity values, in source order.
            let args = makeCallArguments();
            let first = s.stack.size() - e.arg;
            for (let j = first; j < s.stack.size(); j++) {
                if (!args.push(s.stack.getOr(j, -1))) { return failure(); }
            }
            while (s.stack.size() > first) { popValue(s); }
            let kind = call.op[prefix:len(call.op)];
            let target = call.arg;
            if (op == "IndirectCall") { target = popValue(s); }
            let inst = Instruction(block, op, kind, target, -1, makePhiInputs(), args);
            let value = emitValue(f, inst, call.at);
            let width = tupleWidth(kind);
            if (value < 0 || (kind != "Void" && width == 0 && !s.stack.push(value))) { return failure(); }
            for (let j = 0; j < width; j++) {
                let field = extractValue(block, tupleElement(kind, j), value, j);
                let part = emitValue(f, field, call.at);
                if (part < 0 || !s.stack.push(part)) { return failure(); }
            }
            i += 2;
            continue;
        }
        if (e.op == "BreakStmt" || e.op == "ContinueStmt") {
            if (paths.label < 0 || e.arg != paths.label) { return failure(); }
            if (e.op == "BreakStmt") {
                if (!capture(paths.leaves, block, s)) { return failure(); }
            } else if (!capture(paths.repeats, block, s)) { return failure(); }
            block = -1;
        } else if (e.op == "trap") {
            if (!f.blocks.set(block, Block(noStore(), "trap", -1, -1, -1))) { return failure(); }
            block = -1;
        } else if (e.op == "return") {
            let result = events.getOr(0, missing()).op;
            let width = tupleWidth(result);
            let id = -1;
            if (result == "Void") { id = -1; }
            else if (width == 0) { id = popValue(s); }
            else {
                if (s.stack.size() != width) { return failure(); }
                let fields = makeCallArguments();
                for (let j = 0; j < width; j++) {
                    if (!fields.push(s.stack.getOr(j, -1))) { return failure(); }
                }
                while (s.stack.size() > 0) { popValue(s); }
                id = emitValue(f, packValue(block, result, fields), e.at);
            }
            if ((result != "Void" && id < 0) || s.stack.size() != 0 || !f.blocks.set(block, returnValueId(id))) { return failure(); }
            block = -1;
        } else if (!emitEvent(f, s, block, e)) { return failure(); }
        i++;
    }
    return Exit(block, i);
}

@private func lowerBody(events: Events, f: ScalarFlow, signatures: Signatures, literalCount: Int = 0, linked: Bool = false) -> FlowCheck {
    let state = State(makeRegisters(), makeFlowQueue(), makeEdges());
    let exit = region(f, events, 1, newBlock(f), state, 0, targets(-1));
    if (exit.next != events.size()) {
        return FlowCheck(false, exit.block, -1, "invalid scalar control flow", 0);
    }
    if (exit.block >= 0) {
        if (events.getOr(0, missing()).op != "Void" || state.stack.size() != 0 ||
            !f.blocks.set(exit.block, returnValueId(-1))) {
            return FlowCheck(false, exit.block, -1, "invalid scalar control flow", 0);
        }
    }
    if (linked) { return verifySSAStructure(f.blocks, f.code, events.getOr(0, missing()).op, signatures, literalCount); }
    return verifyLinkedSSA(f.blocks, f.code, events.getOr(0, missing()).op, signatures, literalCount);
}

@private func signatureOf(events: Events) -> ScalarSignature {
    let header = events.getOr(0, missing());
    let params = makeSlotTypes();
    for (let i = 1; i < events.size(); i++) {
        let op = events.getOr(i, missing()).op;
        if (!startsWith(op, "param")) { break; }
        params.push(op[5:len(op)]);
    }
    return ScalarSignature(header.arg, header.op, params);
}

func lowerScalar(text: String, f: ScalarFlow) -> FlowCheck {
    let events = makeEvents();
    if (f.blocks.size() != 0 || f.code.size() != 0 || f.locations.size() != 0 || !decode(text, events)) {
        return FlowCheck(false, -1, -1, "invalid scalar input", 0);
    }
    let signatures = makeSignatures();
    let sig = signatureOf(events);
    if (sig.binding < 0 || !signatures.push(sig)) {
        return FlowCheck(false, -1, -1, "invalid scalar signature", 0);
    }
    return lowerBody(events, f, signatures);
}

specialize Projections = std.SharedVector(String);
specialize EventStreams = std.SharedVector(Events);
specialize ScalarBodies = std.SharedVector(ScalarFlow);
struct ScalarProgram { let signatures: Signatures; let bodies: ScalarBodies; let literals: SlotTypes; let externals: SlotTypes; }
func scalarProgram() -> ScalarProgram { return ScalarProgram(makeSignatures(), makeScalarBodies(), makeSlotTypes(), makeSlotTypes()); }


// All bodies have passed structural verification. Grow the origin sets to
// a least fixed point across forward calls, recursion and mutual recursion.
@private func solveReturns(program: ScalarProgram, reachable: Int) -> FlowCheck {
    let summaries = makeReturnOrigins();
    for (let i = 0; i < program.bodies.size(); i++) {
        let f = program.bodies.getOr(i, scalarFlow());
        let sig = program.signatures.getOr(i, ScalarSignature(-1, "", makeSlotTypes()));
        let origins = bitSet(0);
        if (carriesAddress(sig.result)) {
            origins = bitSet(f.code.size());
            seedReturns(f.blocks, origins);
        }
        if (!summaries.push(origins)) { return FlowCheck(false, -1, i, "origin allocation failed", 0); }
    }
    let changed = true;
    while (changed) {
        changed = false;
        for (let i = 0; i < summaries.size(); i++) {
            let origins = summaries.getOr(i, bitSet(0));
            if (origins.size() == 0) { continue; }
            let before = origins.count();
            let f = program.bodies.getOr(i, scalarFlow());
            let check = traceReturns(f.code, origins, program.signatures, summaries);
            // Program-level failures identify the offending function by slot.
            if (!check.ok) { return FlowCheck(false, check.block, i, check.message, 0); }
            if (origins.count() != before) { changed = true; }
        }
    }
    return FlowCheck(true, -1, -1, "", reachable);
}

// Each source is one projectFlow(...).text from the same compilation.
// Collect all signatures before resolving any calls, including recursive edges.
func lowerProgram(sources: Projections, program: ScalarProgram) -> FlowCheck {
    if (sources.size() == 0 || program.signatures.size() != 0 || program.bodies.size() != 0) {
        return FlowCheck(false, -1, -1, "expected projections and empty program", 0);
    }
    let streams = makeEventStreams();
    for (let i = 0; i < sources.size(); i++) {
        let events = makeEvents();
        if (!decode(sources.getOr(i, ""), events)) {
            return FlowCheck(false, -1, i, "invalid scalar input", 0);
        }
        if (!streams.push(events)) { return FlowCheck(false, -1, i, "stream allocation failed", 0); }
    }
    return lowerEvents(streams, program);
}

// Source analysis already has typed events and does not need the text bridge.
func lowerEvents(streams: EventStreams, program: ScalarProgram) -> FlowCheck {
    return linkEvents(streams, program, makeSignatures());
}

func linkEvents(streams: EventStreams, program: ScalarProgram, helpers: Signatures) -> FlowCheck {
    if (streams.size() == 0 || program.signatures.size() != 0 || program.bodies.size() != 0) {
        return FlowCheck(false, -1, -1, "expected events and empty program", 0);
    }
    for (let i = 0; i < streams.size(); i++) {
        let events = streams.getOr(i, makeEvents());
        let sig = signatureOf(events);
        if (sig.binding < 0 || signatureIndex(program.signatures, sig.binding) >= 0) {
            return FlowCheck(false, -1, i, "invalid or duplicate function binding", 0);
        }
        if (!program.signatures.push(sig)) { return FlowCheck(false, -1, i, "signature allocation failed", 0); }
    }
    for (let i = 0; i < helpers.size(); i++) {
        let sig = helpers.getOr(i, ScalarSignature(-1, "", makeSlotTypes()));
        if (signatureIndex(program.signatures, sig.binding) >= 0 || !program.signatures.push(sig)) {
            return FlowCheck(false, -1, i, "invalid helper signature", 0);
        }
    }
    let reachable = 0;
    for (let i = 0; i < streams.size(); i++) {
        let events = streams.getOr(i, makeEvents());
        let f = scalarFlow();
        // Keep declaration indices aligned with the semantic function table.
        if (program.externals.getOr(i, "") != "") {
            if (!program.bodies.push(f)) { return FlowCheck(false, -1, i, "body allocation failed", 0); }
            continue;
        }
        let check = lowerBody(events, f, program.signatures, program.literals.size(), true);
        if (!check.ok) { return check; }
        if (!program.bodies.push(f)) { return FlowCheck(false, -1, i, "body allocation failed", 0); }
        reachable = reachable + check.reachable;
    }
    return solveReturns(program, reachable);
}

// Split at function boundaries, then use the same linker and verifier as
// explicitly supplied projections. The entry is always at index zero.
func lowerProjected(text: String, program: ScalarProgram) -> FlowCheck {
    let bytes = view(text);
    let sources = makeProjections();
    let start = 0;
    while (start < bytes.size()) {
        let end = bytes.find("\n\n", start);
        if (end < 0) { end = bytes.size() - 1; }
        if (end <= start || end + 2 == bytes.size() ||
            !sources.push(toString(bytes[start:end + 1]))) {
            return FlowCheck(false, -1, -1, "invalid program projection", 0);
        }
        start = end + 2;
    }
    return lowerProgram(sources, program);
}
