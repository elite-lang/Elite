// Dense points, numbered from zero. The caller supplies graph access and
// state storage. The stack contains each point at most once.
func propagatePoints(count: Int, entry: Int, budget: Int,
                     degree: Fn(Int, Int), target: Fn(Int, Int, Int),
                     visit: Fn(Int, Bool), merge: Fn(Int, Int, Bool, Bool)) -> Bool {
    if (entry < 0 || entry >= count) { return false; }
    let stack = new Int[count];
    defer delete[] stack;
    let status = new Int[count];
    defer delete[] status;
    // 0 unseen, 1 visited, 2 queued.
    for (let i = 0; i < count; i++) { status[i] = 0; }
    stack[0] = entry;
    status[entry] = 2;
    let size = 1;
    let steps = 0;
    while (size > 0) {
        if (steps >= budget) { return false; }
        steps++;
        size--;
        let point = stack[size];
        status[point] = 1;
        if (!visit(point)) { return false; }
        let n = degree(point);
        if (n < 0) { return false; }
        for (let i = 0; i < n; i++) {
            let next = target(point, i);
            if (next < 0 || next >= count) { return false; }
            let first = status[next] == 0;
            let changed = merge(point, next, first);
            if ((first || changed) && status[next] != 2) {
                stack[size] = next;
                size++;
                status[next] = 2;
            }
        }
    }
    return true;
}
