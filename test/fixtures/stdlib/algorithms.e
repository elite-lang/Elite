import std.bitset;
struct Token { let kind: Int; let text: String; }
specialize Tokens = std.Vector(Token);
specialize Queue = std.Deque(Int);
specialize Batches = std.Deque(Tokens);
specialize Positions = std.Set(Int);
specialize Heap = std.PriorityQueue(Int);
specialize Numbers = std.Vector(Int);
func before(a: Token, b: Token) -> Bool { return a.kind < b.kind; }
func identifier(t: Token) -> Bool { return t.kind == 2; }
func plusOne(n: Int) -> Int { return n + 1; }
func even(n: Int) -> Bool { return n % 2 == 0; }

func main() -> Int {
    let bits = bitSet(257);
    let alias = bits;
    if (bits.add(-1) || bits.add(257) || bits.erase(0)) { return 1; }
    for (let i = 0; i < 257; i++) {
        if (!alias.add(i) || bits.add(i)) { return 2; }
    }
    if (bits.count() != 257 || !bits.erase(31) || !bits.erase(255)) { return 3; }
    let copy = bits.clone();
    bits.clear();
    if (alias.count() != 0 || copy.count() != 255) { return 4; }
    bits.add(31);
    bits.add(32);
    if (!bits.intersectWith(copy) || bits.count() != 1 || !bits.contains(32)) { return 5; }
    if (!bits.unionWith(copy) || bits.count() != 255) { return 6; }
    let empty = bitSet(0);
    if (bits.unionWith(empty) || empty.add(0) || empty.count() != 0) { return 7; }
    if (!bits.toggle(0) || bits.contains(0) || !bits.toggle(0) || !bits.contains(0)) { return 17; }
    if (bits.toggle(-1) || bits.toggle(257)) { return 18; }
    let other = bits.clone();
    other.clear();
    other.add(32);
    if (!bits.differenceWith(other) || bits.contains(32) || bits.count() != 254) { return 19; }
    if (bits.differenceWith(empty)) { return 20; }

    let q = makeQueue();
    if (q.popFront() || q.popBack() || q.reserve(-1)) { return 8; }
    for (let i = 0; i < 4; i++) { q.pushBack(i); }
    q.popFront();
    q.popFront();
    q.pushBack(4);
    q.pushBack(5);
    q.pushFront(1);
    for (let i = 0; i < 5; i++) {
        if (q.getOr(i, -1) != i + 1) { return 9; }
    }
    let snap = q.clone();
    q.clear();
    if (snap.frontOr(-1) != 1 || snap.backOr(-1) != 5 || q.size() != 0) { return 10; }
    if (!snap.popBack() || snap.backOr(-1) != 4) { return 11; }
    if (!snap.set(0, 9) || snap.frontOr(-1) != 9 || snap.set(-1, 0) || snap.set(4, 0)) { return 21; }
    let copied = snap.cloneWith(plusOne);
    if (copied.frontOr(-1) != 10 || snap.frontOr(-1) != 9) { return 25; }

    let v = makeTokens();
    let key = Token(2, "");
    v.sortBy(before);
    if (v.lowerBound(key, before) != 0 || v.findIf(identifier) != -1) { return 12; }
    v.push(Token(3, "c"));
    v.push(Token(2, "b"));
    v.push(Token(1, "a"));
    v.push(Token(2, "d"));
    v.sortBy(before);
    if (v.lowerBound(key, before) != 1 || v.upperBound(key, before) != 3) { return 13; }
    if (v.findIf(identifier) != 1 || v.countIf(identifier) != 2) { return 14; }
    if (v.frontOr(key).kind != 1 || v.backOr(key).kind != 3) { return 22; }
    v.reverse();
    if (v.getOr(0, key).text != "c" || v.getOr(3, key).text != "a") { return 15; }
    let batches = makeBatches();
    batches.pushFront(v);
    let saved = batches.clone();
    batches.popBack();
    let result = saved.frontOr(v);
    if (result.size() != 4) { return 16; }
    if (v.eraseIf(identifier) != 2 || v.size() != 2 || v.findIf(identifier) != -1) { return 23; }
    if (!v.pop() || v.size() != 1 || v.backOr(key).kind != 3 || !v.pop() || v.pop()) { return 24; }

    let nums = makeNumbers();
    nums.push(1);
    nums.push(2);
    nums.push(3);
    if (!nums.any(even) || nums.all(even)) { return 26; }
    let evens = nums.filter(even);
    if (evens.size() != 1 || evens.getOr(0, 0) != 2 || nums.size() != 3) { return 27; }

    let left = makePositions();
    let right = makePositions();
    left.add(1);
    left.add(2);
    right.add(2);
    right.add(3);
    let united = left.unionWith(right);
    let shared = left.intersectWith(right);
    let only = left.differenceWith(right);
    if (united.size() != 3 || shared.size() != 1 || shared.getOr(0, 0) != 2 || only.size() != 1 || only.getOr(0, 0) != 1) { return 28; }

    let heap = makeHeap();
    if (heap.pop() || heap.size() != 0) { return 29; }
    if (!heap.push(3) || !heap.push(1) || !heap.push(2) || heap.topOr(-1) != 1) { return 30; }
    if (!heap.pop() || heap.topOr(-1) != 2 || !heap.pop() || heap.topOr(-1) != 3 || !heap.pop() || heap.pop()) { return 31; }
    return 42;
}
