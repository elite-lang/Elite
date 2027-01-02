// Copies share one lock and one protected Int. The heap state stays put.
struct Mutex { let state: const *Void; }
struct Guard { let state: const *Void; let ok: Bool; }
struct Cond { let state: const *Void; }

@private func elite_mutex_create(initial: Int) -> *Void;
@private func elite_mutex_retain(state: *Void) -> Void;
@private func elite_mutex_release(state: *Void) -> Void;
@private func elite_mutex_lock(state: *Void) -> Void;
@private func elite_mutex_trylock(state: *Void) -> Int;
@private func elite_mutex_unlock(state: *Void) -> Void;
@private func elite_mutex_get(state: *Void) -> Int;
@private func elite_mutex_set(state: *Void, value: Int) -> Void;
@private func elite_cond_create() -> *Void;
@private func elite_cond_retain(state: *Void) -> Void;
@private func elite_cond_release(state: *Void) -> Void;
@private func elite_cond_wait(cond: *Void, mutex: *Void) -> Void;
@private func elite_cond_notify(state: *Void) -> Void;
@private func elite_cond_notify_all(state: *Void) -> Void;
@private func elite_sync_fail(message: String) -> Void;
@private func elite_sync_held() -> Int;

func locksHeld() -> Int { return elite_sync_held(); }
func syncAbort(message: String) -> Void { elite_sync_fail(message); }

func mutex(initial: Int) -> Mutex {
    return Mutex(elite_mutex_create(initial));
}

func cond() -> Cond {
    return Cond(elite_cond_create());
}

lifecycle @shareMutex = onBindingCopied(exclusive, 0);
lifecycle @dropMutex = onScopeExit(exclusive, 0);
lifecycle @dropGuard = onScopeExit(exclusive, 0);
lifecycle @shareCond = onBindingCopied(exclusive, 0);
lifecycle @dropCond = onScopeExit(exclusive, 0);

@shareMutex func retainMutex(m: Mutex) -> Void { elite_mutex_retain(m.state); }
@dropMutex func releaseMutex(m: Mutex) -> Void { elite_mutex_release(m.state); }
@dropGuard func releaseGuard(g: Guard) -> Void {
    if (g.ok) { elite_mutex_unlock(g.state); }
}
@shareCond func retainCond(c: Cond) -> Void { elite_cond_retain(c.state); }
@dropCond func releaseCond(c: Cond) -> Void { elite_cond_release(c.state); }

func lock(m: Mutex) -> Guard {
    elite_mutex_lock(m.state);
    return Guard(m.state, true);
}

func tryLock(m: Mutex) -> Guard {
    if (elite_mutex_trylock(m.state) == 0) {
        return Guard(m.state, false);
    }
    return Guard(m.state, true);
}

func get(g: Guard) -> Int {
    if (!g.ok) { elite_sync_fail("guard is not holding a lock"); }
    return elite_mutex_get(g.state);
}

func set(g: Guard, value: Int) -> Void {
    if (!g.ok) { elite_sync_fail("guard is not holding a lock"); }
    elite_mutex_set(g.state, value);
}

func wait(c: Cond, g: Guard) -> Void {
    if (!g.ok) { elite_sync_fail("guard is not holding a lock"); }
    elite_cond_wait(c.state, g.state);
}

func notify(c: Cond) -> Void { elite_cond_notify(c.state); }
func notifyAll(c: Cond) -> Void { elite_cond_notify_all(c.state); }
