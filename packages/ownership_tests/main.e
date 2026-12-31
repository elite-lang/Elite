import ownership;

func expect(actual: Int, expected: Int) -> Int {
    if (actual == expected) { return 1; }
    return -1;
}

func main() -> Int {
    const a = eval(borrowShared(owned(), 0));
    const b = eval(borrowShared(a, 29));
    const c = eval(endBorrow(pointerRead(b, 0), 0));
    let shared: [Int; expect(ownerRead(b), b)];
    let duplicate: [Int; expect(borrowShared(b, 0), -5)];
    let readonly: [Int; expect(pointerWrite(b, 29), -7)];
    let expired: [Int; expect(pointerRead(c, 0), -6)];
    let remaining: [Int; expect(pointerRead(c, 29), c)];
    let conflict: [Int; expect(borrowMut(c, 1), -3)];
    let blockedMove: [Int; expect(moveOut(c), -3)];
    let blockedDrop: [Int; expect(dropOwner(c), -3)];
    let blockedWrite: [Int; expect(ownerWrite(c), -3)];
    const m = eval(borrowMut(endBorrow(c, 29), 2));
    let exclusive: [Int; expect(pointerWrite(m, 2), m)];
    let wrong: [Int; expect(endBorrow(m, 3), -6)];
    let noRead: [Int; expect(ownerRead(m), -3)];
    let noShare: [Int; expect(borrowShared(m, 0), -3)];
    let noMut: [Int; expect(borrowMut(m, 1), -3)];
    const freeState = eval(endBorrow(m, 2));
    let released: [Int; expect(freeState, owned())];
    const moved = eval(moveOut(freeState));
    @checkOwnership(moved);
    let afterMove: [Int; expect(ownerRead(moved), -1)];
    let twice: [Int; expect(dropOwner(dropOwner(owned())), -2)];
    let low: [Int; expect(borrowShared(owned(), -1), -4)];
    let high: [Int; expect(borrowMut(owned(), 30), -4)];
    let sticky: [Int; expect(endBorrow(ownerWrite(b), 0), -3)];
    let same: [Int; expect(joinOwner(a, a), a)];
    let divergent: [Int; expect(joinOwner(moved, owned()), -8)];
    return 0;
}
