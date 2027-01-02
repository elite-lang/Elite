import compiler.flow;

// Two paths meet at point 3. The longer path must force a second
// visit there, and the self-loop must eventually stop changing.
func main() -> Int {
    let graph = makeEdges();
    let states = makePoints();
    for (let i = 0; i < 5; i++) {
        graph.push(makePoints());
        states.push(0);
    }
    addEdge(graph, 0, 1);
    addEdge(graph, 0, 2);
    addEdge(graph, 1, 4);
    addEdge(graph, 2, 3);
    addEdge(graph, 4, 3);
    addEdge(graph, 3, 3);
    let visit: Fn(Int, Bool) = (point: Int) => {
        states.set(point, if (point == 1) { 2 } else { if (point == 2) { 1 } else { states.getOr(point, 0) } });
        return true;
    };
    let merge: Fn(Int, Int, Bool, Bool) = (from: Int, to: Int, first: Bool) => {
        let before = states.getOr(to, 0);
        let after = before | states.getOr(from, 0);
        states.set(to, after);
        return before != after;
    };
    if (!propagate(graph, 0, 16, visit, merge)) { return 1; }
    if (states.getOr(3, 0) != 3) { return 2; }
    if (propagate(graph, 0, 1, visit, merge)) { return 3; }
    return 42;
}
