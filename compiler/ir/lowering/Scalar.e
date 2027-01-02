import compiler.ir.flow;
import compiler.analysis;
import std.strings;

// One projection describes one function. Binding IDs are shared within a
// compilation. Value IDs index both code and locations.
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
struct Incoming { let block: Int; let locals: Registers; }
specialize Edges = std.Vector(Incoming);
// Inline regions share exits across branch and loop snapshots only.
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
        let param = Instruction(0, "parameter", ty, s.locals.size(), -1, makePhiInputs(), makeCallArguments());
        let id = emitValue(f, param, e.at);
        return id >= 0 && s.locals.push(Register(e.arg, id));
    }
    if (e.op == "discard") { return popValue(s) >= 0; }
    let inst = intValue(block, e.arg);
    if (e.op == "putchar") {
        inst = Instruction(block, "putchar", "Int", popValue(s), -1, makePhiInputs(), makeCallArguments());
    } else if (e.op == "bool") {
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
        if (block < 0) { return failure(); }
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
            if (!startsWith(call.op, "call")) { return failure(); }
            let kind = call.op[4:len(call.op)];
            let width = tupleWidth(kind);
            if (kind != "Int" && kind != "Bool" && kind != "Void" && width == 0) { return failure(); }
            if (e.arg < 0 || e.arg > s.stack.size() || call.arg < 0) { return failure(); }
            // Nested calls consume only the top arity values, in source order.
            let args = makeCallArguments();
            let first = s.stack.size() - e.arg;
            for (let j = first; j < s.stack.size(); j++) {
                if (!args.push(s.stack.getOr(j, -1))) { return failure(); }
            }
            while (s.stack.size() > first) { popValue(s); }
            let value = emitValue(f, callValue(block, kind, call.arg, args), call.at);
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

@private func lowerBody(events: Events, f: ScalarFlow, signatures: Signatures) -> FlowCheck {
    let state = State(makeRegisters(), makeFlowQueue(), makeEdges());
    let exit = region(f, events, 1, newBlock(f), state, 0, targets(-1));
    if (exit.block != -1 || exit.next != events.size()) {
        return FlowCheck(false, exit.block, -1, "invalid scalar control flow", 0);
    }
    return verifyLinkedSSA(f.blocks, f.code, events.getOr(0, missing()).op, signatures);
}

@private func signatureOf(events: Events) -> ScalarSignature {
    let header = events.getOr(0, missing());
    let params = makeSlotTypes();
    for (let i = 1; i < events.size(); i++) {
        let op = events.getOr(i, missing()).op;
        if (op == "paramInt") { params.push("Int"); }
        else if (op == "paramBool") { params.push("Bool"); }
        else { break; }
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

specialize Projections = std.Vector(String);
specialize EventStreams = std.Vector(Events);
specialize ScalarBodies = std.Vector(ScalarFlow);
struct ScalarProgram { let signatures: Signatures; let bodies: ScalarBodies; }
func scalarProgram() -> ScalarProgram { return ScalarProgram(makeSignatures(), makeScalarBodies()); }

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
    let reachable = 0;
    for (let i = 0; i < streams.size(); i++) {
        let events = streams.getOr(i, makeEvents());
        let f = scalarFlow();
        let check = lowerBody(events, f, program.signatures);
        if (!check.ok) { return check; }
        if (!program.bodies.push(f)) { return FlowCheck(false, -1, i, "body allocation failed", 0); }
        reachable = reachable + check.reachable;
    }
    return FlowCheck(true, -1, -1, "", reachable);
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
            !sources.push(toString(bytes.subview(start, end + 1)))) {
            return FlowCheck(false, -1, -1, "invalid program projection", 0);
        }
        start = end + 2;
    }
    return lowerProgram(sources, program);
}
