import compiler.ir.flow;
import compiler.analysis;
import std.strings;

// One projection describes one function. Binding IDs are local to that
// projection. Value IDs index both code and locations.
struct FlowLocation { let line: Int; let column: Int; }
specialize FlowLocations = std.Vector(FlowLocation);
struct ScalarFlow {
    let blocks: FlowBlocks;
    let code: Instructions;
    let locations: FlowLocations;
}
func scalarFlow() -> ScalarFlow {
    return ScalarFlow(makeFlowBlocks(), makeInstructions(), makeFlowLocations());
}

struct Event { let op: String; let arg: Int; let at: FlowLocation; }
specialize Events = std.Vector(Event);
@private func missing() -> Event { return Event("", -1, FlowLocation(0, 0)); }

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
        let arg = parseInt(bytes.subview(a + 1, b));
        let line = parseInt(bytes.subview(b + 1, c));
        let column = parseInt(bytes.subview(c + 1, d));
        if (!arg.ok || !line.ok || !column.ok || line.value < 0 || column.value < 0) { return false; }
        let op = toString(bytes.subview(i, a));
        if (!events.push(Event(op, arg.value, FlowLocation(line.value, column.value)))) { return false; }
        i = d + 1;
    }
    return events.size() > 0;
}

struct Register { let symbol: Int; let value: Int; }
specialize Registers = std.Vector(Register);
struct State { let locals: Registers; let stack: FlowQueue; }
@private func snapshot(s: State) -> State { return State(s.locals.clone(), s.stack.clone()); }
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
    if (e.op == "read" || e.op == "write" || e.op == "paramInt" || e.op == "paramBool") {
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
        let ty = "Int";
        if (e.op == "paramBool") { ty = "Bool"; }
        let param = Instruction(0, "parameter", ty, s.locals.size(), -1, makePhiInputs());
        let id = emitValue(f, param, e.at);
        return id >= 0 && s.locals.push(Register(e.arg, id));
    }
    let inst = intValue(block, e.arg);
    if (e.op == "bool") {
        if (e.arg != 0 && e.arg != 1) { return false; }
        inst = boolValue(block, e.arg == 1);
    } else if (e.op != "int") {
        let right = popValue(s);
        let left = popValue(s);
        if (left < 0 || right < 0) { return false; }
        let kind = "Bool";
        if (e.op == "Add" || e.op == "Subtract" || e.op == "Multiply") { kind = "Int"; }
        inst = binaryValue(block, e.op, kind, left, right);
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
@private func splitFlow(f: ScalarFlow, events: Events, i: Int, block: Int, s: State, depth: Int) -> Exit {
    let condition = popValue(s);
    if (condition < 0) { return failure(); }
    let yes = newBlock(f);
    let no = newBlock(f);
    if (yes < 0 || no < 0 || !f.blocks.set(block, branchValue(condition, yes, no))) { return failure(); }
    let left = snapshot(s);
    let right = snapshot(s);
    let a = region(f, events, i + 1, yes, left, depth + 1);
    if (a.next < 0 || events.getOr(a.next, missing()).op != "else") { return failure(); }
    let b = region(f, events, a.next + 1, no, right, depth + 1);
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

// Reserve loop-carried definitions before lowering the test. Only symbols
// written inside this loop need phis. Bind the backedge after lowering the body.
@private func loopFlow(f: ScalarFlow, events: Events, i: Int, block: Int, s: State, depth: Int) -> Exit {
    if (s.stack.size() != 0) { return failure(); }
    let header = newBlock(f);
    if (header < 0 || !f.blocks.set(block, jump(noStore(), header))) { return failure(); }
    let before = snapshot(s);
    let at = events.getOr(i, missing()).at;
    let nesting = 1;
    for (let k = i + 1; k < events.size(); k++) {
        let e = events.getOr(k, missing());
        if (e.op == "loop") { nesting++; }
        if (e.op == "back") { nesting--; }
        if (nesting == 0) { break; }
        if (e.op != "write") { continue; }
        let j = lookup(s, e.arg);
        if (j < 0) { continue; }
        let x = before.locals.getOr(j, Register(-1, -1));
        if (s.locals.getOr(j, Register(-1, -1)).value != x.value) { continue; }
        let phi = phiInputsValue(header, valueType(f, x.value), makePhiInputs());
        let id = emitValue(f, phi, at);
        if (id < 0 || !s.locals.set(j, Register(x.symbol, id))) { return failure(); }
    }
    let headers = snapshot(s);
    let test = region(f, events, i + 1, header, s, depth + 1);
    if (test.block < 0 || events.getOr(test.next, missing()).op != "body" || s.stack.size() != 1) {
        return failure();
    }
    let body = newBlock(f);
    let after = newBlock(f);
    if (body < 0 || after < 0 || !f.blocks.set(test.block, branchValue(popValue(s), body, after))) {
        return failure();
    }
    let iteration = snapshot(s);
    let tail = region(f, events, test.next + 1, body, iteration, depth + 1);
    if (tail.block < 0 || events.getOr(tail.next, missing()).op != "back" || iteration.stack.size() != 0) {
        return failure();
    }
    if (!f.blocks.set(tail.block, jump(noStore(), header))) { return failure(); }
    for (let j = 0; j < before.locals.size(); j++) {
        let x = before.locals.getOr(j, Register(-1, -1));
        let id = headers.locals.getOr(j, Register(-1, -1)).value;
        if (id == x.value) { continue; }
        let y = iteration.locals.getOr(j, Register(-1, -1));
        let phi = phiValue(header, valueType(f, x.value), block, x.value, tail.block, y.value);
        if (!f.code.set(id, phi)) { return failure(); }
    }
    return Exit(after, tail.next + 1);
}

@private func region(f: ScalarFlow, events: Events, start: Int, entry: Int, s: State, depth: Int) -> Exit {
    if (depth > 128) { return failure(); }
    let i = start;
    let block = entry;
    while (i < events.size()) {
        let e = events.getOr(i, missing());
        if (e.op == "else" || e.op == "end" || e.op == "body" || e.op == "back") { break; }
        if (e.op == "fallthrough") {
            if (block < 0) {
                while (i < events.size() && events.getOr(i, missing()).op != "finish") { i++; }
                if (i == events.size()) { return failure(); }
            }
            i++;
            continue;
        }
        if (e.op == "finish") { i++; continue; }
        if (block < 0) { return failure(); }
        if (e.op == "loop") {
            let loopExit = loopFlow(f, events, i, block, s, depth);
            if (loopExit.next < 0) { return failure(); }
            block = loopExit.block;
            i = loopExit.next;
            continue;
        }
        if (e.op == "if") {
            let merged = splitFlow(f, events, i, block, s, depth);
            if (merged.next < 0) { return failure(); }
            block = merged.block;
            i = merged.next;
            continue;
        }
        if (e.op == "return") {
            let id = popValue(s);
            if (id < 0 || s.stack.size() != 0 || !f.blocks.set(block, returnValueId(id))) { return failure(); }
            block = -1;
        } else if (!emitEvent(f, s, block, e)) { return failure(); }
        i++;
    }
    return Exit(block, i);
}

func lowerScalar(text: String, f: ScalarFlow) -> FlowCheck {
    let events = makeEvents();
    if (f.blocks.size() != 0 || f.code.size() != 0 || f.locations.size() != 0 || !decode(text, events)) {
        return FlowCheck(false, -1, -1, "invalid scalar input", 0);
    }
    let state = State(makeRegisters(), makeFlowQueue());
    let exit = region(f, events, 1, newBlock(f), state, 0);
    if (exit.block != -1 || exit.next != events.size()) {
        return FlowCheck(false, exit.block, -1, "invalid scalar control flow", 0);
    }
    return verifySSA(f.blocks, f.code, events.getOr(0, missing()).op);
}
