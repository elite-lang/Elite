// Block and slot IDs are zero-based. Execution starts at block 0.
// A block may define one local with a literal before its terminator.
struct Store {
    let slot: Int;
    let kind: String;
    let value: Int;
}

func noStore() -> Store { return Store(-1, "", 0); }
func storeInt(slot: Int, value: Int) -> Store { return Store(slot, "Int", value); }
func storeBool(slot: Int, value: Bool) -> Store {
    if (value) { return Store(slot, "Bool", 1); }
    return Store(slot, "Bool", 0);
}

struct Block {
    let write: Store;
    let op: String;
    let operand: Int;
    let first: Int;
    let second: Int;
}

func jump(write: Store, target: Int) -> Block {
    return Block(write, "jump", -1, target, -1);
}
func branch(write: Store, condition: Int, yes: Int, no: Int) -> Block {
    return Block(write, "branch", condition, yes, no);
}
func returnSlot(write: Store, slot: Int) -> Block {
    return Block(write, "return", slot, -1, -1);
}

specialize FlowBlocks = std.SharedVector(Block);
specialize SlotTypes = std.SharedVector(String);
func branchValue(condition: Int, yes: Int, no: Int) -> Block {
    return branch(noStore(), condition, yes, no);
}
func returnValueId(value: Int) -> Block { return returnSlot(noStore(), value); }
