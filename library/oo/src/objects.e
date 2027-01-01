// Shared Elite layout. Only a pointer crosses the C ABI.
struct ObjectMethods {
    let update: Fn(Int, Int, Int);
    let inspect: Fn(Int, Int, Int);
}

struct Slot {
    let state: Int;
    let config: Int;
    let methods: *ObjectMethods;
    let owners: Int64;
}
struct Handle { let id: Int64; }
func hashKey(h: Handle) -> Int { return Int(h.id % Int64(2147483647)); }
func keysEqual(a: Handle, b: Handle) -> Bool { return a.id == b.id; }
specialize Slots = std.HashMap(Handle, Slot);
struct Table { let slots: Slots; }

func elite_thread_local(create: CFn(*Table), destroy: CFn(*Table, Void)) -> *Table;
func threadSlots() -> *Table { return elite_thread_local(openSlots, closeSlots); }
func elite_next_id() -> Int64;
@c func openSlots() -> *Table { return new Table(makeSlots()); }
@c func closeSlots(table: *Table) -> Void {
    let slots = table.slots;
    while (slots.size() > 0) {
        let key = slots.keyOr(slots.size() - 1, Handle(Int64(0)));
        let slot = slots.getOr(key, Slot(0, 0, null, Int64(0)));
        slots.erase(key);
        delete slot.methods;
    }
    delete table;
}
func lookup(id: Int64) -> Slot {
    let slots = threadSlots().slots;
    return slots.getOr(Handle(id), Slot(0, 0, null, Int64(0)));
}
func ooCreate(state: Int, config: Int, methods: *ObjectMethods) -> Int64 {
    if (methods == null) { return Int64(0); }
    let slots = threadSlots().slots;
    let id = elite_next_id();
    if (id == Int64(0) || !slots.put(Handle(id), Slot(state, config, methods, Int64(1)))) {
        delete methods;
        return Int64(0);
    }
    return id;
}

func ooAlive(id: Int64) -> Bool {
    let slots = threadSlots().slots;
    return slots.contains(Handle(id));
}

func ooAdvance(id: Int64) -> Void {
    let slot = lookup(id);
    if (slot.methods == null) { return; }
    let update = slot.methods.update;
    let next = update(slot.state, slot.config);
    // The callback can release its receiver or change its owner count.
    let live = lookup(id);
    if (live.methods != null) {
        live.state = next;
        let slots = threadSlots().slots;
        slots.put(Handle(id), live);
    }
}

func ooValue(id: Int64) -> Int {
    let slot = lookup(id);
    if (slot.methods == null) { return 0; }
    let inspect = slot.methods.inspect;
    return inspect(slot.state, slot.config);
}

func ooDrop(id: Int64) -> Void {
    let slot = lookup(id);
    let slots = threadSlots().slots;
    if (slots.erase(Handle(id))) { delete slot.methods; }
}

func ooRetain(id: Int64) -> Void {
    let slot = lookup(id);
    if (slot.methods != null) {
        slot.owners = slot.owners + Int64(1);
        let slots = threadSlots().slots;
        slots.put(Handle(id), slot);
    }
}

func ooRelease(id: Int64) -> Void {
    let slot = lookup(id);
    if (slot.methods == null) { return; }
    if (slot.owners == Int64(1)) { ooDrop(id); }
    else {
        slot.owners = slot.owners - Int64(1);
        let slots = threadSlots().slots;
        slots.put(Handle(id), slot);
    }
}

func ooTwice(id: Int64) -> Void {
    ooAdvance(id);
    ooAdvance(id);
}

func increment(n: Int, unused: Int) -> Int { return n + 1; }
func addStep(n: Int, step: Int) -> Int { return n + step; }
func current(n: Int, unused: Int) -> Int { return n; }

func ooCounter(initial: Int) -> Int64 {
    return ooCreate(initial, 0, new ObjectMethods(increment, current));
}

func ooStepCounter(initial: Int, step: Int) -> Int64 {
    return ooCreate(initial, step, new ObjectMethods(addStep, current));
}
