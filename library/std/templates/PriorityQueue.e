template PriorityQueue(T: Type) {
    // Binary min-heap. The smallest value under `<` leaves first.
    struct Self { let items: std.Vector(T); }
    func makeSelf() -> Self { return Self(std.Vector(T)()); }
    func size(q: Self) -> Int { return size(q.items); }
    func clear(q: Self) -> Void { clear(q.items); }
    func clone(q: Self) -> Self { return Self(clone(q.items)); }

    @private func __less(q: Self, i: Int, j: Int) -> Bool {
        return q.items.state.slots[i].box.value < q.items.state.slots[j].box.value;
    }

    @private func __swap(q: Self, i: Int, j: Int) -> Void {
        let tmp = q.items.state.slots[i];
        q.items.state.slots[i] = q.items.state.slots[j];
        q.items.state.slots[j] = tmp;
    }

    func push(q: Self, value: T) -> Bool {
        if (!push(q.items, value)) { return false; }
        let i = size(q) - 1;
        while (i > 0) {
            let parent = (i - 1) / 2;
            if (!__less(q, i, parent)) { return true; }
            __swap(q, i, parent);
            i = parent;
        }
        return true;
    }

    func topOr(q: Self, fallback: T) -> T {
        return getOr(q.items, 0, fallback);
    }

    func pop(q: Self) -> Bool {
        let n = size(q);
        if (n == 0) { return false; }
        if (n == 1) { return pop(q.items); }
        set(q.items, 0, q.items.state.slots[n - 1].box.value);
        pop(q.items);
        let i = 0;
        let count = size(q);
        while (true) {
            let left = i * 2 + 1;
            let right = left + 1;
            let smallest = i;
            if (left < count && __less(q, left, smallest)) { smallest = left; }
            if (right < count && __less(q, right, smallest)) { smallest = right; }
            if (smallest == i) { return true; }
            __swap(q, i, smallest);
            i = smallest;
        }
    }
}
