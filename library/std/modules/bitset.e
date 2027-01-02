struct BitState { let refs: Int; let width: Int; let words: [Int;]; }
struct BitSet { let state: const *BitState; }

func bitSet(width: Int) -> BitSet {
    if (width <= 0) { return BitSet(new BitState(1, 0, new Int[1])); }
    return BitSet(new BitState(1, width, new Int[(width - 1) / 32 + 1]));
}

lifecycle @share = onBindingCopied(exclusive, 0);
lifecycle @release = onScopeExit(exclusive, 0);
@share func retainBits(s: BitSet) -> Void { s.state.refs += 1; }
@release func releaseBits(s: BitSet) -> Void {
    let p = s.state;
    p.refs -= 1;
    if (p.refs == 0) { delete[] p.words; delete p; }
}

func size(s: BitSet) -> Int { return s.state.width; }
func contains(s: BitSet, i: Int) -> Bool {
    if (i < 0 || i >= size(s)) { return false; }
    return (s.state.words[i / 32] & (1 << (i % 32))) != 0;
}
func add(s: BitSet, i: Int) -> Bool {
    if (i < 0 || i >= size(s) || contains(s, i)) { return false; }
    let p = s.state;
    p.words[i / 32] = p.words[i / 32] | (1 << (i % 32));
    return true;
}
func erase(s: BitSet, i: Int) -> Bool {
    if (!contains(s, i)) { return false; }
    let p = s.state;
    p.words[i / 32] = p.words[i / 32] ^ (1 << (i % 32));
    return true;
}
func toggle(s: BitSet, i: Int) -> Bool {
    if (i < 0 || i >= size(s)) { return false; }
    let p = s.state;
    p.words[i / 32] = p.words[i / 32] ^ (1 << (i % 32));
    return true;
}
func count(s: BitSet) -> Int {
    let n = 0;
    for (let i = 0; i < len(s.state.words); i++) {
        let bits = UInt32(s.state.words[i]);
        while (bits != UInt32(0)) {
            bits = bits & (bits - UInt32(1));
            n++;
        }
    }
    return n;
}
func clear(s: BitSet) -> Void {
    for (let i = 0; i < len(s.state.words); i++) { s.state.words[i] = 0; }
}
func unionWith(s: BitSet, other: BitSet) -> Bool {
    if (size(s) != size(other)) { return false; }
    for (let i = 0; i < len(s.state.words); i++) {
        s.state.words[i] = s.state.words[i] | other.state.words[i];
    }
    return true;
}
func intersectWith(s: BitSet, other: BitSet) -> Bool {
    if (size(s) != size(other)) { return false; }
    for (let i = 0; i < len(s.state.words); i++) {
        s.state.words[i] = s.state.words[i] & other.state.words[i];
    }
    return true;
}
func differenceWith(s: BitSet, other: BitSet) -> Bool {
    if (size(s) != size(other)) { return false; }
    for (let i = 0; i < len(s.state.words); i++) {
        // Keep unused high bits clear: s & ~other == s & (s xor other).
        s.state.words[i] = s.state.words[i] & (s.state.words[i] ^ other.state.words[i]);
    }
    return true;
}
func clone(s: BitSet) -> BitSet {
    let copy = bitSet(size(s));
    unionWith(copy, s);
    return copy;
}
