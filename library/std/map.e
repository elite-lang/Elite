// A small string-keyed dictionary. Nodes own their links, keys are immutable.
struct MapEntry {
    let key: String;
    let value: Int;
    let next: *MapEntry;
}
struct MapState {
    let refs: Int;
    let count: Int;
    let head: *MapEntry;
}
struct StringMap { let state: const *MapState; }
struct MapResult { let ok: Bool; let value: Int; }

func stringMap() -> StringMap { return StringMap(new MapState(1, 0, null)); }

lifecycle @share = onBindingCopied(exclusive, 0);
lifecycle @release = onScopeExit(exclusive, 0);

@share func retainMap(m: StringMap) -> Void {
    m.state.refs = m.state.refs + 1;
}

func clearMap(m: StringMap) -> Void {
    let p = m.state;
    while (p.head != null) {
        let old = p.head;
        p.head = old.next;
        delete old;
    }
    p.count = 0;
}

@release func releaseMap(m: StringMap) -> Void {
    let p = m.state;
    p.refs = p.refs - 1;
    if (p.refs == 0) {
        clearMap(m);
        delete p;
    }
}

func count(m: StringMap) -> Int { return m.state.count; }

@private func findEntry(m: StringMap, key: String) -> *MapEntry {
    let entry = m.state.head;
    while (entry != null) {
        if (entry.key == key) { return entry; }
        entry = entry.next;
    }
    return null;
}

func contains(m: StringMap, key: String) -> Bool {
    return findEntry(m, key) != null;
}

func get(m: StringMap, key: String) -> MapResult {
    let entry = findEntry(m, key);
    if (entry == null) { return MapResult(false, 0); }
    return MapResult(true, entry.value);
}

// Returns true for a newly inserted key, false for an update.
func put(m: StringMap, key: String, value: Int) -> Bool {
    let entry = findEntry(m, key);
    if (entry != null) {
        entry.value = value;
        return false;
    }
    let p = m.state;
    p.head = new MapEntry(key, value, p.head);
    p.count = p.count + 1;
    return true;
}

func erase(m: StringMap, key: String) -> Bool {
    let p = m.state;
    let entry = p.head;
    let previous: *MapEntry = null;
    while (entry != null) {
        if (entry.key == key) {
            if (previous == null) { p.head = entry.next; }
            else { previous.next = entry.next; }
            delete entry;
            p.count = p.count - 1;
            return true;
        }
        previous = entry;
        entry = entry.next;
    }
    return false;
}

func clone(m: StringMap) -> StringMap {
    let copy = stringMap();
    let entry = m.state.head;
    while (entry != null) {
        put(copy, entry.key, entry.value);
        entry = entry.next;
    }
    return copy;
}
