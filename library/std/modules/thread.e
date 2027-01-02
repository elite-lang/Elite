import std.atomic;
import std.channel;
import std.sync;

// One record shape lets every worker share the same start and wait helpers.
struct ThreadJob {
    let kind: Int;
    let intEntry: Fn(Int, Int);
    let mutexEntry: Fn(Mutex, Int);
    let mutexIntEntry: Fn(Mutex, Int, Int);
    let atomicEntry: Fn(AtomicInt, Int);
    let atomicIntEntry: Fn(AtomicInt, Int, Int);
    let channelEntry: Fn(Channel, Int);
    let channelIntEntry: Fn(Channel, Int, Int);
    let mutexAtomicEntry: Fn(Mutex, AtomicInt, Int);
    let mutexAtomicIntEntry: Fn(Mutex, AtomicInt, Int, Int);
    let mutexCondEntry: Fn(Mutex, Cond, Int);
    let mutexCondIntEntry: Fn(Mutex, Cond, Int, Int);
    let mutexChannelEntry: Fn(Mutex, Channel, Int);
    let mutexChannelIntEntry: Fn(Mutex, Channel, Int, Int);
    let mutex: Mutex;
    let atomic: AtomicInt;
    let channel: Channel;
    let cond: Cond;
    let input: Int;
    let output: Int;
    let handle: *Void;
}

@private func elite_thread_start(run: CFn(*ThreadJob, Void), job: *ThreadJob) -> *Void;
@private func elite_thread_join(handle: *Void) -> Void;
@private func elite_thread_sleep(millis: Int64) -> Void;

func unusedInt(x: Int) -> Int { return x; }
func unusedMutex(m: Mutex) -> Int { return 0; }
func unusedMutexInt(m: Mutex, x: Int) -> Int { return x; }
func unusedAtomic(a: AtomicInt) -> Int { return 0; }
func unusedAtomicInt(a: AtomicInt, x: Int) -> Int { return x; }
func unusedChannel(c: Channel) -> Int { return 0; }
func unusedChannelInt(c: Channel, x: Int) -> Int { return x; }
func unusedMutexAtomic(m: Mutex, a: AtomicInt) -> Int { return 0; }
func unusedMutexAtomicInt(m: Mutex, a: AtomicInt, x: Int) -> Int { return x; }
func unusedMutexCond(m: Mutex, c: Cond) -> Int { return 0; }
func unusedMutexCondInt(m: Mutex, c: Cond, x: Int) -> Int { return x; }
func unusedMutexChannel(m: Mutex, c: Channel) -> Int { return 0; }
func unusedMutexChannelInt(m: Mutex, c: Channel, x: Int) -> Int { return x; }

@c func runThreadJob(job: *ThreadJob) -> Void {
    if (job.kind == 0) {
        let entry = job.intEntry;
        job.output = entry(job.input);
    } else if (job.kind == 1) {
        let entry = job.mutexEntry;
        job.output = entry(job.mutex);
    } else if (job.kind == 2) {
        let entry = job.mutexIntEntry;
        job.output = entry(job.mutex, job.input);
    } else if (job.kind == 3) {
        let entry = job.atomicEntry;
        job.output = entry(job.atomic);
    } else if (job.kind == 4) {
        let entry = job.atomicIntEntry;
        job.output = entry(job.atomic, job.input);
    } else if (job.kind == 5) {
        let entry = job.channelEntry;
        job.output = entry(job.channel);
    } else if (job.kind == 6) {
        let entry = job.channelIntEntry;
        job.output = entry(job.channel, job.input);
    } else if (job.kind == 7) {
        let entry = job.mutexAtomicEntry;
        job.output = entry(job.mutex, job.atomic);
    } else if (job.kind == 8) {
        let entry = job.mutexAtomicIntEntry;
        job.output = entry(job.mutex, job.atomic, job.input);
    } else if (job.kind == 9) {
        let entry = job.mutexCondEntry;
        job.output = entry(job.mutex, job.cond);
    } else if (job.kind == 10) {
        let entry = job.mutexCondIntEntry;
        job.output = entry(job.mutex, job.cond, job.input);
    } else if (job.kind == 11) {
        let entry = job.mutexChannelEntry;
        job.output = entry(job.mutex, job.channel);
    } else if (job.kind == 12) {
        let entry = job.mutexChannelIntEntry;
        job.output = entry(job.mutex, job.channel, job.input);
    }
}

func requireUnlocked() -> Void {
    if (locksHeld() > 0) { syncAbort("join while holding a lock"); }
}

func startThreadJob(job: *ThreadJob) -> Bool {
    job.handle = elite_thread_start(runThreadJob, job);
    return job.handle != null;
}

func waitThreadJob(job: *ThreadJob) -> Void {
    requireUnlocked();
    if (job.handle != null) {
        elite_thread_join(job.handle);
        job.handle = null;
    }
}

func finishThreadJob(job: *ThreadJob) -> Int {
    waitThreadJob(job);
    return job.output;
}

func sleep(millis: Int64) -> Void { elite_thread_sleep(millis); }

func idleMutex() -> Mutex { return mutex(0); }
func idleAtomic() -> AtomicInt { return atomic(0); }
func idleChannel() -> Channel { return channel(1); }
func idleCond() -> Cond { return cond(); }
