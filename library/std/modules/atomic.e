// Copies share one sequentially consistent Int.
struct AtomicInt { let state: const *Void; }

@private func elite_atomic_create(initial: Int) -> *Void;
@private func elite_atomic_retain(state: *Void) -> Void;
@private func elite_atomic_release(state: *Void) -> Void;
@private func elite_atomic_load(state: *Void) -> Int;
@private func elite_atomic_store(state: *Void, value: Int) -> Void;
@private func elite_atomic_fetch_add(state: *Void, delta: Int) -> Int;

func atomic(initial: Int) -> AtomicInt {
    return AtomicInt(elite_atomic_create(initial));
}

lifecycle @shareAtomic = onBindingCopied(exclusive, 0);
lifecycle @dropAtomic = onScopeExit(exclusive, 0);

@shareAtomic func retainAtomic(a: AtomicInt) -> Void { elite_atomic_retain(a.state); }
@dropAtomic func releaseAtomic(a: AtomicInt) -> Void { elite_atomic_release(a.state); }

func load(a: AtomicInt) -> Int { return elite_atomic_load(a.state); }
func store(a: AtomicInt, value: Int) -> Void { elite_atomic_store(a.state, value); }
func fetchAdd(a: AtomicInt, delta: Int) -> Int { return elite_atomic_fetch_add(a.state, delta); }
