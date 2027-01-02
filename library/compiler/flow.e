// Dense zero-based program points. The caller owns transfer and join.
// A changed state schedules the point once, including on back edges.
specialize Points = std.Vector(Int);
specialize Edges = std.Vector(Points);
specialize Pending = std.Set(Int);
struct Worklist { let stack: Points; let pending: Pending; }

func worklist() -> Worklist { return Worklist(makePoints(), makePending()); }
func schedule(w: Worklist, point: Int) -> Void {
    if (w.pending.add(point)) { w.stack.push(point); }
}
func takePoint(w: Worklist) -> Int {
    let last = w.stack.size() - 1;
    if (last < 0) { return -1; }
    let point = w.stack.getOr(last, -1);
    w.stack.removeAt(last);
    w.pending.erase(point);
    return point;
}
func addEdge(edges: Edges, from: Int, to: Int) -> Bool {
    if (from < 0 || from >= edges.size() || to < 0 || to >= edges.size()) { return false; }
    let targets = edges.getOr(from, makePoints());
    return targets.push(to);
}
func reverseEdges(edges: Edges) -> Edges {
    let reversed = makeEdges();
    for (let i = 0; i < edges.size(); i++) { reversed.push(makePoints()); }
    for (let i = 0; i < edges.size(); i++) {
        let targets = edges.getOr(i, makePoints());
        for (let j = 0; j < targets.size(); j++) { addEdge(reversed, targets.getOr(j, 0), i); }
    }
    return reversed;
}

// Visit reachable points to a fixed point. transfer computes a point's
// outgoing state once. merge(from, to, first) stores the incoming state
// and signals a change. State representation belongs to the caller.
func propagate(edges: Edges, entry: Int, budget: Int, transferPoint: Fn(Int, Bool),
               mergeEdge: Fn(Int, Int, Bool, Bool)) -> Bool {
    if (entry < 0 || entry >= edges.size()) { return false; }
    let work = worklist();
    let seen = makePending();
    schedule(work, entry);
    seen.add(entry);
    let steps = 0;
    while (work.stack.size() > 0) {
        if (steps >= budget) { return false; }
        steps++;
        let point = takePoint(work);
        if (!transferPoint(point)) { return false; }
        let targets = edges.getOr(point, makePoints());
        for (let i = 0; i < targets.size(); i++) {
            let next = targets.getOr(i, -1);
            if (next < 0 || next >= edges.size()) { return false; }
            let first = seen.add(next);
            if (mergeEdge(point, next, first) || first) { schedule(work, next); }
        }
    }
    return true;
}
