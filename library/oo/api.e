// Shared Elite layout. Only a pointer crosses the C ABI.
@private struct ObjectMethods {
    let update: Fn(Int, Int, Int);
    let inspect: Fn(Int, Int, Int);
}

@private func ooCreate(state: Int, config: Int, methods: *ObjectMethods) -> Int64;
@private func ooCounter(initial: Int) -> Int64;
@private func ooStepCounter(initial: Int, step: Int) -> Int64;
@private func ooAlive(id: Int64) -> Bool;
@private func ooAdvance(id: Int64) -> Void;
@private func ooTwice(id: Int64) -> Void;
@private func ooValue(id: Int64) -> Int;
@private func ooDrop(id: Int64) -> Void;

@private func ooRetain(id: Int64) -> Void;
@private func ooRelease(id: Int64) -> Void;

struct Object { let handle: const Int64; }

func Counter(initial: Int) -> Object { return Object(ooCounter(initial)); }
func StepCounter(initial: Int, step: Int) -> Object { return Object(ooStepCounter(initial, step)); }
func makeObject(state: Int, config: Int, update: Fn(Int, Int, Int), inspect: Fn(Int, Int, Int)) -> Object {
    return Object(ooCreate(state, config, new ObjectMethods(update, inspect)));
}

func advance(self: Object) -> Void { ooAdvance(self.handle); }
func twice(self: Object) -> Void { ooTwice(self.handle); }
func value(self: Object) -> Int { return ooValue(self.handle); }
func alive(self: Object) -> Bool { return ooAlive(self.handle); }
func drop(self: Object) -> Void { ooDrop(self.handle); }

// These annotation names belong to this module.
lifecycle @retain = onBindingCopied(exclusive, 0);
lifecycle @drop = onScopeExit(exclusive, 0);

@retain func retainObject(self: Object) -> Void { ooRetain(self.handle); }
@drop func releaseObject(self: Object) -> Void { ooRelease(self.handle); }
