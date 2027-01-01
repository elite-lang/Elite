template Arena(T: Type) {
    // Only the directory moves during growth. Each page owns one typed allocation.
    struct __Page { let items: [T;]; }
    struct __State {
        let refs: Int;
        let epoch: Int64;
        let used: Int;
        let count: Int;
        let pages: [__Page;];
    }
    struct Self { let state: const *__State; }

    func makeSelf() -> Self {
        return Self(new __State(1, freshArenaEpoch(), 0, 0, new __Page[4]));
    }

    lifecycle @__retain = onBindingCopied(exclusive, 0);
    lifecycle @__release = onScopeExit(exclusive, 0);
    @__retain func __share(a: Self) -> Void { a.state.refs += 1; }

    @private func __freePages(a: Self) -> Void {
        let p = a.state;
        while (p.count > 0) {
            p.count -= 1;
            let oldItems = p.pages[p.count].items;
            delete[] oldItems;
        }
        let oldPages = p.pages;
        delete[] oldPages;
        p.used = 0;
    }

    @__release func __drop(a: Self) -> Void {
        let p = a.state;
        p.refs -= 1;
        if (p.refs != 0) { return; }
        __freePages(a);
        delete p;
    }

    func reset(a: Self) -> Void {
        __freePages(a);
        a.state.pages = new __Page[4];
        a.state.epoch = freshArenaEpoch();
    }

    func size(a: Self) -> Int { return a.state.used; }
    func contains(a: Self, id: ArenaId) -> Bool {
        return id.epoch == a.state.epoch && id.index >= 0 && id.index < a.state.used;
    }

    func create(a: Self, item: T) -> ArenaId {
        let p = a.state;
        let index = p.used;
        if (index == 2147483647) { return invalidArenaId(); }
        let page = index / 256;
        let offset = index % 256;
        if (offset == 0) {
            if (p.count == len(p.pages)) {
                let next = new __Page[p.count * 2];
                for (let i = 0; i < p.count; i++) { next[i] = p.pages[i]; }
                let oldPages = p.pages;
                delete[] oldPages;
                p.pages = next;
            }
            p.pages[page] = __Page(new T[256]);
            p.count += 1;
        }
        // A writable slice also enforces the compiler's unmanaged-element rule.
        let available = p.pages[page].items[offset:];
        available[0] = item;
        p.used = index + 1;
        return ArenaId(p.epoch, index);
    }

    func getOr(a: Self, id: ArenaId, fallback: T) -> T {
        if (!contains(a, id)) { return fallback; }
        return a.state.pages[id.index / 256].items[id.index % 256];
    }

    func set(a: Self, id: ArenaId, item: T) -> Bool {
        if (!contains(a, id)) { return false; }
        a.state.pages[id.index / 256].items[id.index % 256] = item;
        return true;
    }
}
