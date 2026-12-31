// One state per resource. Bits 0..29 identify shared loans.
// Bit 30 marks an exclusive loan with its slot in the low bits.
// The two largest Int values mean moved and dropped. Errors are sticky.
func owned() -> Int { return 0; }

@private func live(s: Int) -> Int {
    if (s < 0) { return s; }
    if (s == 2147483646) { return -1; }
    if (s == 2147483647) { return -2; }
    return s;
}

func ownerRead(s: Int) -> Int {
    let state = live(s);
    if (state >= 1073741824) { return -3; }
    return state;
}

func ownerWrite(s: Int) -> Int {
    let state = live(s);
    if (state > 0) { return -3; }
    return state;
}

func moveOut(s: Int) -> Int {
    let state = ownerWrite(s);
    if (state < 0) { return state; }
    return 2147483646;
}

func dropOwner(s: Int) -> Int {
    let state = ownerWrite(s);
    if (state < 0) { return state; }
    return 2147483647;
}

@private func slotCheck(s: Int, id: Int) -> Int {
    let state = live(s);
    if (state < 0) { return state; }
    if (id < 0 || id >= 30) { return -4; }
    return state;
}

func borrowShared(s: Int, id: Int) -> Int {
    let state = slotCheck(ownerRead(s), id);
    if (state < 0) { return state; }
    let bit = 1 << id;
    if ((state & bit) != 0) { return -5; }
    return state | bit;
}

func borrowMut(s: Int, id: Int) -> Int {
    let state = slotCheck(ownerWrite(s), id);
    if (state < 0) { return state; }
    return 1073741824 + id;
}

func pointerRead(s: Int, id: Int) -> Int {
    let state = slotCheck(s, id);
    if (state < 0) { return state; }
    if (state >= 1073741824) {
        if (state == 1073741824 + id) { return state; }
        return -6;
    }
    if ((state & (1 << id)) == 0) { return -6; }
    return state;
}

func pointerWrite(s: Int, id: Int) -> Int {
    let state = pointerRead(s, id);
    if (state < 0) { return state; }
    if (state < 1073741824) { return -7; }
    return state;
}

func endBorrow(s: Int, id: Int) -> Int {
    let state = pointerRead(s, id);
    if (state < 0) { return state; }
    if (state >= 1073741824) { return owned(); }
    return state ^ (1 << id);
}

// Conservative join for two paths tracking the same resource.
func joinOwner(a: Int, b: Int) -> Int {
    if (a < 0) { return a; }
    if (b < 0) { return b; }
    if (a != b) { return -8; }
    return a;
}

// Use as a fixed array length to make --check reject a failed trace.
func checkedLength(s: Int) -> Int {
    if (s < 0) { return s; }
    return 1;
}

// Compile-time assertion for package authors testing a transition sequence.
macro checkOwnership(state) {
    let proof: [Int; checkedLength(state)];
    return 0;
}

// A complete store can initialize a previously consumed binding.
func replaceOwner(s: Int) -> Int {
    if (s == 2147483646 || s == 2147483647) { return owned(); }
    return ownerWrite(s);
}
