// Shared Elite layout. Only a pointer crosses the C ABI.
struct ObjectMethods {
    let update: Fn(Int, Int, Int);
    let inspect: Fn(Int, Int, Int);
}

// Only the storage adapter knows where object state lives.
func slotCreate(state: Int, config: Int, methods: *ObjectMethods) -> Int64;
func slotAlive(id: Int64) -> Bool;
func slotState(id: Int64) -> Int;
func slotConfig(id: Int64) -> Int;
func slotMethods(id: Int64) -> *ObjectMethods;
func slotWrite(id: Int64, state: Int) -> Void;
func slotDrop(id: Int64) -> Void;
func slotOwners(id: Int64) -> Int64;
func slotSetOwners(id: Int64, owners: Int64) -> Void;

func ooCreate(state: Int, config: Int, methods: *ObjectMethods) -> Int64 {
    let id = slotCreate(state, config, methods);
    if (id == Int64(0)) { delete methods; }
    return id;
}

func ooAlive(id: Int64) -> Bool { return slotAlive(id); }

func ooAdvance(id: Int64) -> Void {
    if (slotAlive(id)) {
        let update = slotMethods(id).update;
        let next = update(slotState(id), slotConfig(id));
        slotWrite(id, next);
    }
}

func ooValue(id: Int64) -> Int {
    if (!slotAlive(id)) { return 0; }
    let inspect = slotMethods(id).inspect;
    return inspect(slotState(id), slotConfig(id));
}

func ooDrop(id: Int64) -> Void {
    if (slotAlive(id)) {
        let methods = slotMethods(id);
        slotDrop(id);
        delete methods;
    }
}

func ooRetain(id: Int64) -> Void {
    if (slotAlive(id)) { slotSetOwners(id, slotOwners(id) + Int64(1)); }
}

func ooRelease(id: Int64) -> Void {
    if (!slotAlive(id)) { return; }
    let count = slotOwners(id);
    if (count == Int64(1)) { ooDrop(id); }
    else { slotSetOwners(id, count - Int64(1)); }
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
