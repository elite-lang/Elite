import library.oo;

// A third implementation supplied by the client, without rebuilding the library.
func scale(n: Int, factor: Int) -> Int { return n * factor; }
func doubled(n: Int, unused: Int) -> Int { return n * 2; }

func main() -> Int {
    let a = Counter(0);
    let b = StepCounter(0, 4);
    let c = makeObject(1, 4, scale, doubled);

    let objects = [a, b, c];
    for (let i = 0; i < 3; i++) {
        let object = objects[i];
        object.twice();
    }
    return a.value() + b.value() + c.value();
}
