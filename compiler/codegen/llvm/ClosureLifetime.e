import compiler.analysis.dataflow;
import compiler.ir.flow;
import compiler.ir.ssa.Scalar;
import std.bitset;
import std.strings;

// Arguments are borrowed for the duration of a call. Closure, call result
// and phi definitions each own a reference until their last live CFG edge.
specialize LiveEnvironments = std.SharedVector(BitSet);
struct ClosureLives {
    let owned: FlowQueue;
    let incoming: LiveEnvironments;
}

@private func useClosure(f: ScalarFlow, live: ClosureLives, block: Int, id: Int) -> Bool {
    let def = f.code.getOr(id, intValue(-1, 0));
    if (def.block == block || def.op == "parameter" || !startsWith(def.kind, "Fn(")) { return false; }
    return live.incoming.getOr(block, bitSet(0)).add(id);
}

func closureLiveness(f: ScalarFlow) -> ClosureLives {
    let live = ClosureLives(makeFlowQueue(), makeLiveEnvironments());
    for (let i = 0; i < f.code.size(); i++) {
        let inst = f.code.getOr(i, intValue(-1, 0));
        if (inst.op != "parameter" && startsWith(inst.kind, "Fn(")) { live.owned.push(i); }
    }
    if (live.owned.size() == 0) { return live; }
    for (let i = 0; i < f.blocks.size(); i++) { live.incoming.push(bitSet(f.code.size())); }
    for (let i = 0; i < f.blocks.size(); i++) {
        let term = f.blocks.getOr(i, jump(noStore(), -1));
        if (term.op == "return") { useClosure(f, live, i, term.operand); }
    }
    for (let i = 0; i < f.code.size(); i++) {
        let v = f.code.getOr(i, intValue(-1, 0));
        if (v.op == "IndirectCall") { useClosure(f, live, v.block, v.left); }
        for (let j = 0; j < v.arguments.size(); j++) {
            useClosure(f, live, v.block, v.arguments.getOr(j, -1));
        }
        // Phi inputs are uses in the predecessor, not in the join.
        for (let j = 0; j < v.inputs.size(); j++) {
            let edge = v.inputs.getOr(j, PhiInput(-1, -1));
            useClosure(f, live, edge.predecessor, edge.value);
        }
    }
    let changed = true;
    let empty = bitSet(0);
    while (changed) {
        changed = false;
        for (let i = f.blocks.size() - 1; i >= 0; i--) {
            let term = f.blocks.getOr(i, jump(noStore(), -1));
            let yes = live.incoming.getOr(term.first, empty);
            let no = live.incoming.getOr(term.second, empty);
            for (let j = 0; j < live.owned.size(); j++) {
                let id = live.owned.getOr(j, -1);
                if ((yes.contains(id) || no.contains(id)) && useClosure(f, live, i, id)) { changed = true; }
            }
        }
    }
    return live;
}

@private func edgeAction(out: std.Vector(UInt8), term: Block, block: Int, id: Int, action: String, yes: Bool, no: Bool) -> Bool {
    let gate = "true";
    if (term.op == "branch" && yes != no) {
        gate = "%edge." + toString(block);
        if (yes) { gate = "%taken." + toString(block); }
    } else if (!yes) { return true; }
    return out.append("  call void @elite." + action + "({ ptr, ptr } %v" + toString(id) + ", i1 " + gate + ")\n");
}

// Retain every incoming phi value before dropping any outgoing ownership.
// In particular a loop can swap two closures on its backedge.
func closeEdge(out: std.Vector(UInt8), f: ScalarFlow, live: ClosureLives, block: Int, term: Block, condition: String) -> Bool {
    if (term.op == "trap") { return true; }
    if (term.op == "return") {
        let result = f.code.getOr(term.operand, intValue(-1, 0));
        if (startsWith(result.kind, "Fn(") &&
            !edgeAction(out, term, block, term.operand, "retain", true, true)) { return false; }
    }
    if (live.owned.size() == 0) { return true; }
    if (term.op == "branch" && !out.append("  %taken." + toString(block) + " = or i1 " + condition + ", false\n  %edge." + toString(block) + " = xor i1 " + condition + ", true\n")) { return false; }
    let empty = bitSet(0);
    for (let i = 0; i < live.owned.size(); i++) {
        let phi = f.code.getOr(live.owned.getOr(i, -1), intValue(-1, 0));
        if (phi.op != "phi") { continue; }
        for (let j = 0; j < phi.inputs.size(); j++) {
            let edge = phi.inputs.getOr(j, PhiInput(-1, -1));
            if (edge.predecessor == block && !edgeAction(out, term, block, edge.value, "retain",
                term.first == phi.block, term.second == phi.block)) { return false; }
        }
    }
    let incoming = live.incoming.getOr(block, empty);
    let yes = live.incoming.getOr(term.first, empty);
    let no = live.incoming.getOr(term.second, empty);
    for (let i = 0; i < live.owned.size(); i++) {
        let id = live.owned.getOr(i, -1);
        let def = f.code.getOr(id, intValue(-1, 0));
        if (def.block != block && !incoming.contains(id)) { continue; }
        if (!edgeAction(out, term, block, id, "release", !yes.contains(id), !no.contains(id))) { return false; }
    }
    return true;
}

// The environment header holds the reference count, destructor, and a link
// used only after the count reaches zero. Destruction is iterative even for
// arbitrarily deep chains of closures capturing earlier closures.
func closureRuntime(out: std.Vector(UInt8), arrays: Bool) -> Bool {
    if (!arrays && !out.append("declare ptr @calloc(i64, i64)\ndeclare void @free(ptr)\n")) { return false; }
    return out.append("%elite.env = type { i64, ptr, ptr }\n" +
        "define internal ptr @elite.capture(ptr %drop, i64 %size) {\n" +
        "  %p = call ptr @calloc(i64 1, i64 %size)\n  %ok = icmp ne ptr %p, null\n" +
        "  br i1 %ok, label %save, label %bad\nbad:\n  call void @llvm.trap()\n  unreachable\n" +
        "save:\n  store i64 1, ptr %p\n  %d = getelementptr %elite.env, ptr %p, i32 0, i32 1\n" +
        "  store ptr %drop, ptr %d\n  ret ptr %p\n}\n" +
        "define internal void @elite.retain({ ptr, ptr } %fn, i1 %on) {\n" +
        "  %p = extractvalue { ptr, ptr } %fn, 1\n  %has = icmp ne ptr %p, null\n" +
        "  %take = and i1 %on, %has\n  br i1 %take, label %inc, label %end\n" +
        "inc:\n  %n = load i64, ptr %p\n  %next = add i64 %n, 1\n  store i64 %next, ptr %p\n" +
        "  br label %end\nend:\n  ret void\n}\n" +
        "define internal ptr @elite.drop({ ptr, ptr } %fn, ptr %head) {\n" +
        "  %p = extractvalue { ptr, ptr } %fn, 1\n  %has = icmp ne ptr %p, null\n" +
        "  br i1 %has, label %dec, label %done\ndec:\n" +
        "  %n = load i64, ptr %p\n  %next = sub i64 %n, 1\n  store i64 %next, ptr %p\n" +
        "  %dead = icmp eq i64 %next, 0\n  br i1 %dead, label %push, label %done\n" +
        "push:\n  %link = getelementptr %elite.env, ptr %p, i32 0, i32 2\n" +
        "  store ptr %head, ptr %link\n  ret ptr %p\ndone:\n  ret ptr %head\n}\n" +
        "define internal void @elite.release({ ptr, ptr } %fn, i1 %on) {\n" +
        "  br i1 %on, label %start, label %end\nstart:\n" +
        "  %head = call ptr @elite.drop({ ptr, ptr } %fn, ptr null)\n  br label %loop\n" +
        "loop:\n  %p = phi ptr [ %head, %start ], [ %next, %drop ]\n  %done = icmp eq ptr %p, null\n" +
        "  br i1 %done, label %end, label %drop\ndrop:\n" +
        "  %link = getelementptr %elite.env, ptr %p, i32 0, i32 2\n  %tail = load ptr, ptr %link\n" +
        "  %d = getelementptr %elite.env, ptr %p, i32 0, i32 1\n  %destroy = load ptr, ptr %d\n" +
        "  %next = call ptr %destroy(ptr %p, ptr %tail)\n  call void @free(ptr %p)\n" +
        "  br label %loop\nend:\n  ret void\n}\n");
}
