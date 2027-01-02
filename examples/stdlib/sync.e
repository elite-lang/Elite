import library.thread;
import std.thread;
import std.sync;
import std.atomic;
import std.channel;

func bump(counter: Mutex, x: Int) -> Int {
    let g = lock(counter);
    let n = get(g) + x;
    set(g, n);
    return n;
}

func note(hits: AtomicInt, x: Int) -> Int {
    return fetchAdd(hits, x);
}

func produce(ch: Channel, x: Int) -> Int {
    if (!send(ch, x)) { return 1; }
    return 0;
}

func main() -> Int {
    let counter = mutex(0);
    let worker = thread bump(counter, 2) else { return 1; };
    bump(counter, 40);
    let remote = join worker;
    let total = 0;
    if (true) {
        let g = lock(counter);
        total = get(g);
    }
    if (total != 42) { return 2; }
    if (remote != 2 && remote != 42) { return 3; }

    let hits = atomic(0);
    let first = thread note(hits, 2) else { return 4; };
    let second = thread note(hits, 40) else { return 5; };
    let firstHit = join first;
    let secondHit = join second;
    if (load(hits) != 42) { return 6; }

    let ch = channel(1);
    let producer = thread produce(ch, 42) else { return 7; };
    let item = recv(ch);
    let sent = join producer;
    close(ch);
    if (!item.ok || item.value != 42 || sent != 0) { return 8; }
    return total;
}
