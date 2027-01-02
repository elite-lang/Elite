import library.compiler.flow;
import compiler.translater.declarations.RuleEval;
import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.typesystem.types.Types;
import std.strings;

specialize OwnerStates = std.Map(Int, Int);
specialize LoanMap = std.Map(Int, Int);
struct OwnState {
    let owners: OwnerStates;
    let loans: LoanMap;
    let slots: NodeRefs;
}
specialize OwnStates = std.SharedVector(OwnState);
specialize EventOps = std.SharedVector(String);
specialize EventNodes = std.SharedVector(Int);
specialize LiveSets = std.SharedVector(Assigned);
specialize DeferLists = std.SharedVector(Symbols);

struct Trace {
    let ops: EventOps;
    let nodes: EventNodes;
    let owners: EventNodes;
    let loans: EventNodes;
    let edges: Edges;
    let locals: Assigned;
    let parents: NodeRefs;
    let cursor: NodeRefs;
    let stopped: NodeRefs;
    let heads: Symbols;
    let exits: Symbols;
    let defers: DeferLists;
}

@private func emptyState() -> OwnState {
    return OwnState(makeOwnerStates(), makeLoanMap(), makeNodeRefs());
}

@private func cloneState(s: OwnState) -> OwnState {
    return OwnState(s.owners.clone(), s.loans.clone(), s.slots.clone());
}

@private func here(tr: Trace) -> Int { return tr.cursor.getOr(0, 0); }
@private func moveTo(tr: Trace, id: Int) -> Void { tr.cursor.put(0, id); }
@private func halted(tr: Trace) -> Bool { return tr.stopped.getOr(0, 0) != 0; }
@private func halt(tr: Trace, value: Int) -> Void { tr.stopped.put(0, value); }

@private func point(tr: Trace, op: String, node: Int, owner: Int, loan: Int) -> Int {
    tr.ops.push(op);
    tr.nodes.push(node);
    tr.owners.push(owner);
    tr.loans.push(loan);
    tr.edges.push(makePoints());
    return tr.ops.size() - 1;
}

@private func connect(tr: Trace, from: Int, to: Int) -> Void {
    addEdge(tr.edges, from, to);
}

@private func emit(tr: Trace, op: String, node: Int, owner: Int, loan: Int) -> Void {
    if (halted(tr)) { return; }
    let next = point(tr, op, node, owner, loan);
    connect(tr, here(tr), next);
    moveTo(tr, next);
}

@private func placeRoot(a: Analysis, id: Int) -> Int {
    let t = a.tree;
    let kind = kindOf(t, id);
    if (kind == "Identifier") { return a.bindings.getOr(id, 0); }
    if (kind == "MemberExpr") { return placeRoot(a, childOf(t, id, "object")); }
    if (kind == "IndexExpr") { return placeRoot(a, childOf(t, id, "object")); }
    if (kind == "SliceExpr") { return placeRoot(a, childOf(t, id, "object")); }
    if (kind == "UnaryExpr" && (textOf(t, id, "op") == "*" || textOf(t, id, "op") == "ref" || textOf(t, id, "op") == "mut ref")) {
        return placeRoot(a, childOf(t, id, "operand"));
    }
    return 0;
}

@private func isBorrow(t: AstTree, id: Int) -> Bool {
    return kindOf(t, id) == "UnaryExpr" && (textOf(t, id, "op") == "ref" || textOf(t, id, "op") == "mut ref");
}

@private func calleeOf(a: Analysis, id: Int) -> Int {
    let bound = a.bindings.getOr(id, 0);
    if (bound != 0) { return bound; }
    let callee = childOf(a.tree, id, "callee");
    bound = a.bindings.getOr(callee, 0);
    if (bound != 0) { return bound; }
    if (kindOf(a.tree, callee) == "MemberExpr") {
        return a.bindings.getOr(childOf(a.tree, callee, "member"), 0);
    }
    return 0;
}

@private func argValue(t: AstTree, arg: Int) -> Int {
    if (kindOf(t, arg) == "NamedArg") { return childOf(t, arg, "value"); }
    return arg;
}

@private func paramFor(t: AstTree, fn: Int, args: Symbols, index: Int) -> Int {
    let params = parameters(t, fn);
    let arg = args.getOr(index, 0);
    if (kindOf(t, arg) == "NamedArg") {
        let label = textOf(t, arg, "name");
        for (let i = 0; i < params.size(); i++) {
            if (declName(t, params.getOr(i, 0)) == label) { return params.getOr(i, 0); }
        }
        return 0;
    }
    return params.getOr(index, 0);
}

@private func borrowPlace(a: Analysis, tr: Trace, site: Int, place: Int, loan: Int, exclusive: Bool) -> Void {
    let owner = placeRoot(a, place);
    walkExpr(a, tr, place);
    let action = "Shared";
    if (exclusive) { action = "Exclusive"; }
    emit(tr, action, site, owner, loan);
    if (loan != 0 && owner != 0) { tr.parents.put(loan, owner); }
}

@private func walkCall(a: Analysis, tr: Trace, id: Int) -> Void {
    let t = a.tree;
    let node = astNode(t, id);
    let args = makeSymbols();
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field == "arguments") { args.push(item.child); }
    }
    let callee = childOf(t, id, "callee");
    if (callName(t, callee) == "view" && args.size() == 1 && calleeOf(a, id) == 0) {
        borrowPlace(a, tr, id, args.getOr(0, 0), id, false);
        return;
    }
    if (ownsUnit(a, fileOf(t, id)) && callName(t, callee) == "replace" && calleeOf(a, id) == 0 && args.size() == 2) {
        let dest = argValue(t, args.getOr(0, 0));
        walkExpr(a, tr, dest);
        let owner = placeRoot(a, dest);
        let action = "Write";
        if (kindOf(t, dest) == "Identifier") { action = "Replace"; }
        emit(tr, action, id, owner, 0);
        walkExpr(a, tr, argValue(t, args.getOr(1, 0)));
        return;
    }
    let fn = calleeOf(a, id);
    let loans = makeSymbols();
    for (let i = 0; i < args.size(); i++) {
        let raw = args.getOr(i, 0);
        let arg = argValue(t, raw);
        let param = paramFor(t, fn, args, i);
        let mode = "";
        if (param != 0) { mode = borrowMode(t, childOf(t, param, "type")); }
        if (isBorrow(t, arg)) {
            walkExpr(a, tr, arg);
            loans.push(arg);
        } else if (mode != "") {
            borrowPlace(a, tr, arg, arg, arg, mode == "mut ref");
            loans.push(arg);
        } else { walkExpr(a, tr, arg); }
    }
    for (let i = 0; i < loans.size(); i++) { emit(tr, "End", id, 0, loans.getOr(i, 0)); }
}

@private func walkExpr(a: Analysis, tr: Trace, id: Int) -> Void {
    if (id == 0 || halted(tr)) { return; }
    let t = a.tree;
    let kind = kindOf(t, id);
    if (kind == "Identifier") {
        let decl = a.bindings.getOr(id, 0);
        if (decl != 0 && (kindOf(t, decl) == "VarDecl" || kindOf(t, decl) == "Parameter" || kindOf(t, decl) == "MoveDecl")) {
            emit(tr, "Read", id, decl, 0);
        }
        return;
    }
    if (kind == "UnaryExpr") {
        let op = textOf(t, id, "op");
        if (op == "ref" || op == "mut ref") {
            borrowPlace(a, tr, id, childOf(t, id, "operand"), id, op == "mut ref");
            return;
        }
        walkExpr(a, tr, childOf(t, id, "operand"));
        return;
    }
    if (kind == "AssignExpr" || kind == "PostfixExpr") {
        let target = childOf(t, id, "target");
        if (kind == "PostfixExpr") { target = childOf(t, id, "operand"); }
        if (kind == "AssignExpr") { walkExpr(a, tr, childOf(t, id, "value")); }
        let owner = placeRoot(a, target);
        let action = "Write";
        if (kindOf(t, target) == "Identifier" && kind == "AssignExpr" && textOf(t, id, "op") == "=") { action = "Replace"; }
        emit(tr, action, id, owner, 0);
        return;
    }
    if (kind == "CallExpr") { walkCall(a, tr, id); return; }
    if (kind == "BinaryExpr") {
        walkExpr(a, tr, childOf(t, id, "left"));
        walkExpr(a, tr, childOf(t, id, "right"));
        return;
    }
    if (kind == "MemberExpr") {
        walkExpr(a, tr, childOf(t, id, "object"));
        let owner = placeRoot(a, id);
        if (owner != 0) { emit(tr, "Read", id, owner, 0); }
        return;
    }
    if (kind == "IndexExpr") {
        walkExpr(a, tr, childOf(t, id, "object"));
        let node = astNode(t, id);
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.field == "indices") { walkExpr(a, tr, item.child); }
        }
        let owner = placeRoot(a, id);
        if (owner != 0) { emit(tr, "Read", id, owner, 0); }
        return;
    }
    if (kind == "SliceExpr") {
        walkExpr(a, tr, childOf(t, id, "lower"));
        walkExpr(a, tr, childOf(t, id, "upper"));
        let owner = placeRoot(a, childOf(t, id, "object"));
        walkExpr(a, tr, childOf(t, id, "object"));
        emit(tr, "Shared", id, owner, id);
        if (owner != 0) { tr.parents.put(id, owner); }
        return;
    }
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let child = astAt(t, id, i).child;
        if (child != 0) { walkExpr(a, tr, child); }
    }
}

@private func runDefers(a: Analysis, tr: Trace) -> Void {
    if (tr.defers.size() == 0) { return; }
    let actions = tr.defers.getOr(tr.defers.size() - 1, makeSymbols());
    for (let i = actions.size() - 1; i >= 0; i--) {
        walkStmt(a, tr, actions.getOr(i, 0));
    }
}

@private func walkStmt(a: Analysis, tr: Trace, id: Int) -> Void {
    if (id == 0 || halted(tr)) { return; }
    let t = a.tree;
    let kind = kindOf(t, id);
    if (kind == "Block") {
        tr.defers.push(makeSymbols());
        let node = astNode(t, id);
        for (let i = 0; i < node.count; i++) { walkStmt(a, tr, astAt(t, id, i).child); }
        if (!halted(tr)) { runDefers(a, tr); }
        tr.defers.removeAt(tr.defers.size() - 1);
        return;
    }
    if (kind == "VarDecl" || kind == "ConstDecl" || kind == "MoveDecl") {
        tr.locals.add(id);
        emit(tr, "Declare", id, id, 0);
        let init = childOf(t, id, "initializer");
        if (kind == "MoveDecl") { init = childOf(t, id, "value"); }
        if (isBorrow(t, init)) {
            borrowPlace(a, tr, init, childOf(t, init, "operand"), id, textOf(t, init, "op") == "mut ref");
        } else if (kindOf(t, init) == "SliceExpr" ||
            (kindOf(t, init) == "CallExpr" && callName(t, childOf(t, init, "callee")) == "view" && calleeOf(a, init) == 0)) {
            walkExpr(a, tr, init);
            tr.parents.put(id, init);
        } else if (kind == "MoveDecl") {
            walkExpr(a, tr, init);
            let owner = placeRoot(a, init);
            if (owner != 0) { emit(tr, "Move", init, owner, 0); }
        } else { walkExpr(a, tr, init); }
        return;
    }
    if (kind == "MoveStmt") {
        walkExpr(a, tr, childOf(t, id, "value"));
        let src = placeRoot(a, childOf(t, id, "value"));
        let dst = placeRoot(a, childOf(t, id, "target"));
        if (src != 0 && src == dst) { report(a, id, "ownership: overlapping move"); return; }
        if (src != 0) { emit(tr, "Move", id, src, 0); }
        if (dst != 0) { emit(tr, "Replace", id, dst, 0); }
        return;
    }
    if (kind == "ExprStmt") { walkExpr(a, tr, childOf(t, id, "expression")); return; }
    if (kind == "ReturnStmt") {
        walkExpr(a, tr, childOf(t, id, "value"));
        for (let i = tr.defers.size() - 1; i >= 0; i--) {
            let saved = tr.defers.getOr(i, makeSymbols());
            for (let j = saved.size() - 1; j >= 0; j--) { walkStmt(a, tr, saved.getOr(j, 0)); }
        }
        halt(tr, 1);
        return;
    }
    if (kind == "DeleteStmt" || kind == "DeleteArrayStmt") {
        let target = childOf(t, id, "target");
        walkExpr(a, tr, target);
        let owner = placeRoot(a, target);
        if (owner != 0) { emit(tr, "Drop", id, owner, 0); }
        return;
    }
    if (kind == "IfStmt") {
        walkExpr(a, tr, childOf(t, id, "condition"));
        let fork = here(tr);
        let join = point(tr, "Point", id, 0, 0);
        moveTo(tr, fork);
        halt(tr, 0);
        walkStmt(a, tr, childOf(t, id, "thenBranch"));
        if (!halted(tr)) { connect(tr, here(tr), join); }
        let thenStopped = halted(tr);
        let other = childOf(t, id, "elseBranch");
        moveTo(tr, fork);
        halt(tr, 0);
        if (other != 0) { walkStmt(a, tr, other); }
        if (!halted(tr)) { connect(tr, here(tr), join); }
        if (thenStopped && halted(tr)) { halt(tr, 1); return; }
        halt(tr, 0);
        moveTo(tr, join);
        return;
    }
    if (kind == "WhileStmt" || kind == "ForStmt" || kind == "DoWhileStmt") {
        if (kind == "ForStmt") { walkStmt(a, tr, childOf(t, id, "init")); }
        let head = point(tr, "Point", id, 0, 0);
        connect(tr, here(tr), head);
        let exit = point(tr, "Point", id, 0, 0);
        let resume = head;
        if (kind != "WhileStmt") { resume = point(tr, "Point", id, 0, 0); }
        tr.heads.push(resume);
        tr.exits.push(exit);
        moveTo(tr, head);
        halt(tr, 0);
        if (kind != "DoWhileStmt") {
            walkExpr(a, tr, childOf(t, id, "condition"));
            connect(tr, here(tr), exit);
        }
        walkStmt(a, tr, childOf(t, id, "body"));
        // A continue reaches the increment/test even if the body never falls through.
        if (resume != head) {
            if (!halted(tr)) { connect(tr, here(tr), resume); }
            moveTo(tr, resume);
            halt(tr, 0);
        }
        if (kind == "ForStmt") { walkExpr(a, tr, childOf(t, id, "step")); }
        if (kind == "DoWhileStmt") {
            walkExpr(a, tr, childOf(t, id, "condition"));
            connect(tr, here(tr), exit);
        }
        if (!halted(tr)) { connect(tr, here(tr), head); }
        tr.heads.removeAt(tr.heads.size() - 1);
        tr.exits.removeAt(tr.exits.size() - 1);
        halt(tr, 0);
        moveTo(tr, exit);
        return;
    }
    if (kind == "BreakStmt" || kind == "ContinueStmt") {
        if (tr.exits.size() == 0) { return; }
        runDefers(a, tr);
        let target = tr.exits.getOr(tr.exits.size() - 1, 0);
        if (kind == "ContinueStmt") { target = tr.heads.getOr(tr.heads.size() - 1, 0); }
        connect(tr, here(tr), target);
        halt(tr, 1);
        return;
    }
    if (kind == "DeferStmt") {
        if (tr.defers.size() == 0) { tr.defers.push(makeSymbols()); }
        let actions = tr.defers.getOr(tr.defers.size() - 1, makeSymbols());
        actions.push(childOf(t, id, "action"));
        tr.defers.set(tr.defers.size() - 1, actions);
        return;
    }
    walkExpr(a, tr, id);
}

@private func ruleFn(a: Analysis, site: Int, name: String) -> Int {
    let client = fileOf(a.tree, site);
    let visible = a.imports.getOr(client, makeAssigned());
    let found = 0;
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (declName(a.tree, fn) != name) { continue; }
        let provider = fileOf(a.tree, fn);
        if (a.owners.contains(client) && !visible.contains(provider)) { continue; }
        if (a.providers.contains(provider) && !privateDecl(a, fn)) {
            if (found != 0) { return 0; }
            found = fn;
        }
    }
    return found;
}

@private func applyRule(a: Analysis, site: Int, owner: Int, name: String, state: Int, slot: Int, hasSlot: Bool) -> Int {
    let fn = ruleFn(a, site, name);
    if (fn == 0) { report(a, site, "Missing ownership rule: " + name); return -9; }
    let unit = fileOf(a.tree, fn);
    let scope = Scope(a, unit, a.imports.getOr(unit, makeAssigned()), makeSymbols(), makeAssigned(), "Int", false, true, loopPaths(false), makeTypeArgs(), makeNodeTypes());
    let value = evaluateFunction(scope, fn, state, slot, hasSlot);
    if (value.kind != "Int") { report(a, site, "Ownership rule must return Int"); return -9; }
    if (value.number >= 0) { return value.number; }
    let reason = "rejected access";
    if (value.number == -1) { reason = "use after move"; }
    if (value.number == -2) { reason = "use after delete"; }
    if (value.number == -3) { reason = "conflicting borrow"; }
    if (value.number == -4) { reason = "too many simultaneous loans"; }
    if (value.number == -5) { reason = "duplicate loan"; }
    if (value.number == -6) { reason = "expired loan"; }
    if (value.number == -7) { reason = "write through shared reference"; }
    if (value.number == -8) { reason = "inconsistent ownership across paths"; }
    report(a, site, "ownership: " + reason + " for " + declName(a.tree, owner));
    return value.number;
}

@private func loanSlot(state: OwnState, owner: Int) -> Int {
    let slot = 0;
    while (true) {
        let used = false;
        for (let i = 0; i < state.loans.size(); i++) {
            let key = state.loans.keyOr(i, 0);
            if (state.loans.getOr(key, 0) == owner && state.slots.getOr(key, -1) == slot) { used = true; break; }
        }
        if (!used) { return slot; }
        slot++;
    }
    return slot;
}

@private func transfer(a: Analysis, tr: Trace, i: Int, incoming: OwnState) -> OwnState {
    let state = cloneState(incoming);
    let op = tr.ops.getOr(i, "");
    let site = tr.nodes.getOr(i, 0);
    let owner = tr.owners.getOr(i, 0);
    let loan = tr.loans.getOr(i, 0);
    if (op == "Declare") { state.owners.put(owner, 0); return state; }
    if (op == "Shared" || op == "Exclusive") {
        if (owner == 0) { return state; }
        let slot = loanSlot(state, owner);
        let rule = "borrowShared";
        if (op == "Exclusive") { rule = "borrowMut"; }
        let next = applyRule(a, site, owner, rule, state.owners.getOr(owner, 0), slot, true);
        if (next < 0) { return state; }
        state.owners.put(owner, next);
        state.loans.put(loan, owner);
        state.slots.put(loan, slot);
        return state;
    }
    if (op == "Read" || op == "Write" || op == "Replace") {
        if (owner == 0) { return state; }
        if (state.loans.contains(owner)) {
            if (state.owners.contains(owner)) {
                let selfRule = "ownerRead";
                if (op != "Read") { selfRule = "ownerWrite"; }
                applyRule(a, site, owner, selfRule, state.owners.getOr(owner, 0), 0, false);
            }
            let parent = state.loans.getOr(owner, 0);
            let slot = state.slots.getOr(owner, 0);
            let rule = "pointerRead";
            if (op != "Read") { rule = "pointerWrite"; }
            applyRule(a, site, parent, rule, state.owners.getOr(parent, 0), slot, true);
            return state;
        }
        let rule = "ownerRead";
        if (op == "Write") { rule = "ownerWrite"; }
        if (op == "Replace") { rule = "replaceOwner"; }
        let next = applyRule(a, site, owner, rule, state.owners.getOr(owner, 0), 0, false);
        if (next >= 0) { state.owners.put(owner, next); }
        return state;
    }
    if (op == "Move") {
        if (owner == 0) { return state; }
        let next = applyRule(a, site, owner, "moveOut", state.owners.getOr(owner, 0), 0, false);
        if (next >= 0) { state.owners.put(owner, next); }
        return state;
    }
    if (op == "Drop") {
        if (owner == 0) { return state; }
        let next = applyRule(a, site, owner, "dropOwner", state.owners.getOr(owner, 0), 0, false);
        if (next >= 0) { state.owners.put(owner, next); }
        return state;
    }
    return state;
}

@private func sameState(a: OwnState, b: OwnState) -> Bool {
    if (a.owners.size() != b.owners.size() || a.loans.size() != b.loans.size()) { return false; }
    for (let i = 0; i < a.owners.size(); i++) {
        let key = a.owners.keyOr(i, 0);
        if (a.owners.getOr(key, 0) != b.owners.getOr(key, -99)) { return false; }
    }
    for (let i = 0; i < a.loans.size(); i++) {
        let key = a.loans.keyOr(i, 0);
        if (a.loans.getOr(key, 0) != b.loans.getOr(key, -99)) { return false; }
        if (a.slots.getOr(key, -1) != b.slots.getOr(key, -2)) { return false; }
    }
    return true;
}

@private func joinState(a: Analysis, tr: Trace, site: Int, left: OwnState, right: OwnState) -> OwnState {
    let state = cloneState(left);
    let drop = makeSymbols();
    for (let i = 0; i < state.owners.size(); i++) {
        let key = state.owners.keyOr(i, 0);
        if (tr.locals.contains(key) && !right.owners.contains(key)) { drop.push(key); }
    }
    for (let i = 0; i < drop.size(); i++) { state.owners.erase(drop.getOr(i, 0)); }
    for (let i = 0; i < right.owners.size(); i++) {
        let key = right.owners.keyOr(i, 0);
        if (!tr.locals.contains(key) && !state.owners.contains(key)) { state.owners.put(key, 0); }
    }
    if (left.loans.size() != right.loans.size()) {
        report(a, site, "ownership: inconsistent loans across paths");
        return state;
    }
    for (let i = 0; i < left.loans.size(); i++) {
        let key = left.loans.keyOr(i, 0);
        if (!right.loans.contains(key)) {
            report(a, site, "ownership: inconsistent loans across paths");
            return state;
        }
    }
    for (let i = 0; i < state.owners.size(); i++) {
        let key = state.owners.keyOr(i, 0);
        let other = right.owners.getOr(key, 0);
        let joined = applyRule(a, site, key, "joinOwner", state.owners.getOr(key, 0), other, true);
        if (joined >= 0) { state.owners.put(key, joined); }
    }
    return state;
}

@private func liveBefore(tr: Trace, i: Int, outgoing: Assigned) -> Assigned {
    let live = outgoing.clone();
    let op = tr.ops.getOr(i, "");
    let owner = tr.owners.getOr(i, 0);
    let loan = tr.loans.getOr(i, 0);
    if (op == "Declare") { live.erase(owner); return live; }
    if (loan != 0 && op != "End") { live.erase(loan); }
    let key = owner;
    if (op == "End") { key = loan; }
    while (key != 0 && tr.parents.contains(key)) {
        live.add(key);
        key = tr.parents.getOr(key, 0);
    }
    return live;
}

@private func sameLive(a: Assigned, b: Assigned) -> Bool {
    if (a.size() != b.size()) { return false; }
    for (let i = 0; i < a.size(); i++) {
        if (!b.contains(a.getOr(i, 0))) { return false; }
    }
    return true;
}

@private func unionLive(a: Assigned, b: Assigned) -> Assigned {
    let live = a.clone();
    for (let i = 0; i < b.size(); i++) { live.add(b.getOr(i, 0)); }
    return live;
}

@private func solveLive(tr: Trace) -> LiveSets {
    let live = makeLiveSets();
    let work = worklist();
    let preds = reverseEdges(tr.edges);
    for (let i = 0; i < tr.ops.size(); i++) {
        live.push(makeAssigned());
        schedule(work, i);
    }
    while (work.stack.size() > 0) {
        let i = takePoint(work);
        let outgoing = makeAssigned();
        let outs = tr.edges.getOr(i, makePoints());
        for (let j = 0; j < outs.size(); j++) {
            outgoing = unionLive(outgoing, live.getOr(outs.getOr(j, 0), makeAssigned()));
        }
        let next = liveBefore(tr, i, outgoing);
        if (sameLive(next, live.getOr(i, makeAssigned()))) { continue; }
        live.set(i, next);
        let incoming = preds.getOr(i, makePoints());
        for (let j = 0; j < incoming.size(); j++) { schedule(work, incoming.getOr(j, 0)); }
    }
    return live;
}

@private func endLoans(a: Analysis, tr: Trace, site: Int, state: OwnState, live: Assigned) -> OwnState {
    let next = cloneState(state);
    let drop = makeSymbols();
    for (let i = 0; i < next.loans.size(); i++) {
        let key = next.loans.keyOr(i, 0);
        if (!live.contains(key)) { drop.push(key); }
    }
    for (let i = 0; i < drop.size(); i++) {
        let key = drop.getOr(i, 0);
        let owner = next.loans.getOr(key, 0);
        let slot = next.slots.getOr(key, 0);
        let ended = applyRule(a, site, owner, "endBorrow", next.owners.getOr(owner, 0), slot, true);
        if (ended >= 0) { next.owners.put(owner, ended); }
        next.loans.erase(key);
        next.slots.erase(key);
    }
    return next;
}

@private func visitOwner(a: Analysis, tr: Trace, incoming: OwnStates, outgoing: OwnStates, i: Int) -> Bool {
    if (a.issues.size() > 0) { return false; }
    outgoing.set(0, transfer(a, tr, i, incoming.getOr(i, emptyState())));
    return a.issues.size() == 0;
}

@private func mergeOwners(a: Analysis, tr: Trace, incoming: OwnStates, outgoing: OwnStates,
                          live: LiveSets, fn: Int, i: Int, next: Int, first: Bool) -> Bool {
    let out = outgoing.getOr(0, emptyState());
    let carried = endLoans(a, tr, tr.nodes.getOr(i, fn), out, live.getOr(next, makeAssigned()));
    if (tr.ops.getOr(next, "") == "Exit") { carried = emptyState(); }
    if (first) { incoming.set(next, cloneState(carried)); return true; }
    let before = incoming.getOr(next, emptyState());
    let joined = joinState(a, tr, tr.nodes.getOr(next, fn), before, carried);
    if (sameState(joined, before)) { return false; }
    incoming.set(next, joined);
    return true;
}

@private func checkFunctionBody(a: Analysis, fn: Int) -> Void {
    let body = childOf(a.tree, fn, "body");
    if (body == 0) { return; }
    let tr = Trace(makeEventOps(), makeEventNodes(), makeEventNodes(), makeEventNodes(), makeEdges(),
                   makeAssigned(), makeNodeRefs(), makeNodeRefs(), makeNodeRefs(), makeSymbols(), makeSymbols(), makeDeferLists());
    moveTo(tr, point(tr, "Point", fn, 0, 0));
    halt(tr, 0);
    let params = parameters(a.tree, fn);
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        tr.locals.add(param);
        emit(tr, "Declare", param, param, 0);
    }
    tr.defers.push(makeSymbols());
    walkStmt(a, tr, body);
    if (!halted(tr)) { emit(tr, "Exit", fn, 0, 0); }

    let live = solveLive(tr);
    let n = tr.ops.size();
    let incoming = makeOwnStates();
    for (let i = 0; i < n; i++) { incoming.push(emptyState()); }
    let outgoing = makeOwnStates();
    outgoing.push(emptyState());
    let visit: Fn(Int, Bool) = (i: Int) => {
        return visitOwner(a, tr, incoming, outgoing, i);
    };
    let merge: Fn(Int, Int, Bool, Bool) = (i: Int, next: Int, first: Bool) => {
        return mergeOwners(a, tr, incoming, outgoing, live, fn, i, next, first);
    };
    if (!propagate(tr.edges, 0, 100000, visit, merge) && a.issues.size() == 0) {
        report(a, fn, "ownership analysis did not converge");
    }
}

@private func callsBorrowed(a: Analysis, fn: Int) -> Bool {
    let body = childOf(a.tree, fn, "body");
    if (body == 0) { return false; }
    return needsCheck(a, body);
}

@private func needsCheck(a: Analysis, id: Int) -> Bool {
    if (id == 0) { return false; }
    let t = a.tree;
    let kind = kindOf(t, id);
    if (kind == "MoveDecl" || kind == "MoveStmt") { return true; }
    if (kind == "SliceExpr") { return a.owners.contains(fileOf(t, id)); }
    if (kind == "UnaryExpr" && (textOf(t, id, "op") == "ref" || textOf(t, id, "op") == "mut ref")) { return true; }
    if (kind == "CallExpr") {
        let decl = calleeOf(a, id);
        let params = parameters(t, decl);
        for (let i = 0; i < params.size(); i++) {
            if (borrowMode(t, childOf(t, params.getOr(i, 0), "type")) != "") { return true; }
        }
    }
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        if (needsCheck(a, astAt(t, id, i).child)) { return true; }
    }
    return false;
}

@private func lifeLabel(t: AstTree, life: Int, field: String) -> String {
    return textOf(t, childOf(t, life, field), "name");
}

@private func lifecycleEvent(a: Analysis, handler: Int) -> String {
    let t = a.tree;
    let unit = fileOf(t, handler);
    for (let i = 0; i < a.lives.size(); i++) {
        let life = a.lives.getOr(i, 0);
        if (fileOf(t, life) != unit) { continue; }
        if (hasModifier(t, handler, declName(t, life))) { return lifeLabel(t, life, "event"); }
    }
    return "";
}

@private func handlerType(a: Analysis, fn: Int) -> String {
    let params = parameters(a.tree, fn);
    if (params.size() == 0) { return ""; }
    return signatureType(a, params.getOr(0, 0), "type");
}

@private func refreshLives(a: Analysis) -> Void {
    if (a.names.lifeIndex.size() == 2 &&
        a.names.lifeIndex.getOr(0, -1) == a.functions.size() &&
        a.names.lifeIndex.getOr(1, -1) == a.lives.size()) { return; }
    a.names.handlers.clear();
    a.names.events.clear();
    a.names.policies.clear();
    a.names.copyCache.clear();
    a.names.manageCache.clear();
    a.names.lifeIndex.clear();
    let t = a.tree;
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (kindOf(t, fn) != "FunctionDecl") { continue; }
        let event = lifecycleEvent(a, fn);
        if (event == "") { continue; }
        a.names.handlers.push(fn);
        let ty = handlerType(a, fn);
        a.names.events.put(ty + "\n" + event, "1");
        let unit = fileOf(t, fn);
        for (let j = 0; j < a.lives.size(); j++) {
            let life = a.lives.getOr(j, 0);
            if (fileOf(t, life) != unit) { continue; }
            if (!hasModifier(t, fn, declName(t, life))) { continue; }
            if (lifeLabel(t, life, "event") == "onScopeExit" && lifeLabel(t, life, "policy") == "exclusive") {
                a.names.policies.put(ty, "exclusive");
            }
        }
    }
    a.names.lifeIndex.push(a.functions.size());
    a.names.lifeIndex.push(a.lives.size());
}

@private func typeHasEvent(a: Analysis, ty: String, event: String) -> Bool {
    if (a.lives.size() == 0) { return false; }
    refreshLives(a);
    return a.names.events.getOr(ty + "\n" + event, "") == "1";
}

@private func exclusiveExit(a: Analysis, ty: String) -> Bool {
    if (a.lives.size() == 0) { return false; }
    refreshLives(a);
    return a.names.policies.getOr(ty, "") == "exclusive";
}

@private func cacheKey(a: Analysis, site: Int, ty: String) -> String {
    return toString(fileOf(a.tree, site)) + "\n" + ty;
}

@private func typeLayout(a: Analysis, site: Int, ty: String) -> RecordLayout {
    let empty = RecordLayout(0, makeTypeArgs());
    let unit = fileOf(a.tree, site);
    let scope = Scope(a, unit, a.imports.getOr(unit, makeAssigned()), makeSymbols(), makeAssigned(), "", false, true, loopPaths(false), makeTypeArgs(), makeNodeTypes());
    let record = recordFor(scope, ty);
    if (record != 0) { return recordLayout(a, record); }
    let family = familyName(ty);
    if (family == "" || family == "Fn" || family == "CFn") { return empty; }
    let template = genericRecord(scope, family);
    if (template <= 0) { return empty; }
    let params = parameters(a.tree, template);
    let parts = typeParts(ty);
    if (params.size() != parts.size()) { return empty; }
    let bound = makeTypeArgs();
    for (let i = 0; i < params.size(); i++) {
        bound.put(textOf(a.tree, params.getOr(i, 0), "name"), parts.getOr(i, ""));
    }
    return RecordLayout(childOf(a.tree, template, "body"), bound);
}

func managedValue(a: Analysis, site: Int, ty: String) -> Bool {
    if (ty == "" || pointerBase(ty) != "" || sliceElementName(ty) != "") { return false; }
    let element = arrayElement(ty);
    if (element != "") { return managedValue(a, site, element); }
    refreshLives(a);
    let key = cacheKey(a, site, ty);
    if (a.names.manageCache.contains(key)) { return a.names.manageCache.getOr(key, "") == "1"; }
    let managed = false;
    if (typeHasEvent(a, ty, "onScopeExit") || typeHasEvent(a, ty, "onBindingCopied") ||
        typeHasEvent(a, ty, "onBindingMoved") || typeHasEvent(a, ty, "onBindingCreated")) { managed = true; }
    else {
        let layout = typeLayout(a, site, ty);
        let body = layout.body;
        if (body != 0) {
            let node = astNode(a.tree, body);
            for (let i = 0; i < node.count; i++) {
                let field = astAt(a.tree, body, i).child;
                if (managedValue(a, site, applyTypes(layout.args, annotation(a.tree, field, "type")))) { managed = true; }
            }
        }
    }
    if (managed) { a.names.manageCache.put(key, "1"); }
    else { a.names.manageCache.put(key, "0"); }
    return managed;
}

func needsCopied(a: Analysis, site: Int, ty: String) -> Bool {
    if (ty == "" || ty == "Int" || ty == "Bool" || ty == "String" || ty == "Float") { return false; }
    if (pointerBase(ty) != "" || sliceElementName(ty) != "") { return false; }
    let element = arrayElement(ty);
    if (element != "") { return needsCopied(a, site, element); }
    refreshLives(a);
    let key = cacheKey(a, site, ty);
    if (a.names.copyCache.contains(key)) { return a.names.copyCache.getOr(key, "") == "1"; }
    let copied = false;
    if (typeHasEvent(a, ty, "onBindingCopied")) { copied = false; }
    else if (exclusiveExit(a, ty)) { copied = true; }
    else {
        let layout = typeLayout(a, site, ty);
        let body = layout.body;
        if (body != 0) {
            let node = astNode(a.tree, body);
            for (let i = 0; i < node.count; i++) {
                let field = astAt(a.tree, body, i).child;
                if (needsCopied(a, site, applyTypes(layout.args, annotation(a.tree, field, "type")))) { copied = true; }
            }
        }
    }
    if (copied) { a.names.copyCache.put(key, "1"); }
    else { a.names.copyCache.put(key, "0"); }
    return copied;
}

@private func sliceElementName(name: String) -> String {
    if (startsWith(name, "[]const ")) { return name[8:len(name)]; }
    if (startsWith(name, "[]")) { return name[2:len(name)]; }
    return "";
}

func checkCopied(s: Scope, id: Int, ty: String) -> Void {
    if (!s.checking || id == 0) { return; }
    let t = s.analysis.tree;
    let kind = kindOf(t, id);
    if (kind == "NamedArg") { checkCopied(s, childOf(t, id, "value"), ty); return; }
    if (kind != "Identifier" && kind != "MemberExpr" && kind != "IndexExpr" &&
        !(kind == "UnaryExpr" && textOf(t, id, "op") == "*")) { return; }
    if (needsCopied(s.analysis, id, ty)) { reject(s, id, "Copy of managed value requires onBindingCopied"); }
}

@private func pointerUse(a: Analysis, id: Int, param: Int, deref: Bool) -> Bool {
    if (id == 0 || a.issues.size() != 0) { return true; }
    let t = a.tree;
    let kind = kindOf(t, id);
    if (kind == "Identifier" && a.bindings.getOr(id, 0) == param && !deref) { return false; }
    if (kind == "UnaryExpr" && textOf(t, id, "op") == "*") {
        return pointerUse(a, childOf(t, id, "operand"), param, true);
    }
    if (kind == "MemberExpr") {
        if (!pointerUse(a, childOf(t, id, "object"), param, true)) { return false; }
        return pointerUse(a, childOf(t, id, "member"), param, false);
    }
    if (kind == "IndexExpr") {
        if (!pointerUse(a, childOf(t, id, "object"), param, true)) { return false; }
        let node = astNode(t, id);
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.field == "indices" && !pointerUse(a, item.child, param, false)) { return false; }
        }
        return true;
    }
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        if (!pointerUse(a, astAt(t, id, i).child, param, false)) { return false; }
    }
    return true;
}

func verifyLegacyPointer(s: Scope, arg: Int, fn: Int, param: Int) -> Void {
    if (!s.checking || fn == 0 || param == 0) { return; }
    let a = s.analysis;
    if (ownsUnit(a, fileOf(a.tree, fn))) { return; }
    if (pointerBase(signatureType(a, param, "type")) == "") { return; }
    let body = childOf(a.tree, fn, "body");
    let name = declName(a.tree, fn);
    if (body == 0) { reject(s, arg, "Cannot verify pointer lifetime for " + name); return; }
    if (!pointerUse(a, body, param, false)) {
        reject(s, arg, "ownership: cannot prove non-escaping pointer " + declName(a.tree, param));
    }
}

func checkOwnership(a: Analysis) -> Void {
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (a.names.metadata.contains(fn)) { continue; }
        if (genericFunction(a, fn)) {
            let cloned = false;
            for (let j = 0; j < a.clones.size(); j++) {
                if (a.clones.getOr(j, 0) == fn) { cloned = true; break; }
            }
            if (!cloned) { continue; }
        }
        if (!a.owners.contains(fileOf(a.tree, fn)) && !callsBorrowed(a, fn)) { continue; }
        checkFunctionBody(a, fn);
        if (a.issues.size() > 0) { return; }
    }
}
