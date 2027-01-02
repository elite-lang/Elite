// The expansion keeps each job in a stable local until the deferred wait.
struct ThreadJob {
    let entry: Fn(Int, Int);
    let input: Int;
    let output: Int;
    let handle: *Void;
}

@private func elite_thread_start(run: CFn(*ThreadJob, Void), job: *ThreadJob) -> *Void;
@private func elite_thread_join(handle: *Void) -> Void;

@c func runThreadJob(job: *ThreadJob) -> Void {
    let entry = job.entry;
    job.output = entry(job.input);
}

func startThreadJob(job: *ThreadJob) -> Bool {
    job.handle = elite_thread_start(runThreadJob, job);
    return job.handle != null;
}

func waitThreadJob(job: *ThreadJob) -> Void {
    if (job.handle != null) {
        elite_thread_join(job.handle);
        job.handle = null;
    }
}

func finishThreadJob(job: *ThreadJob) -> Int {
    waitThreadJob(job);
    return job.output;
}
