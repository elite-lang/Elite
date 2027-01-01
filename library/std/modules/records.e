// Named specializations preserve the API identity of each operation's result.
struct ValueResult(T: Type) { let ok: Bool; let value: T; }
struct ValuePair(A: Type, B: Type) { let first: A; let second: B; }

// A slot moves a pointer when storage grows. Only the box owns its element.
struct ElementBox(T: Type) { let value: T; }
struct ElementSlot(B: Type) { let box: *B; }
