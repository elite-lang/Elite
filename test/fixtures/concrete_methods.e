import library.oo.views;

interface Readable { func value() -> Int; }

class CounterBase implements Readable {
    let count: Int;
    func value() -> Int { return self.count; }
    func twice() -> Int { return self.value() * 2; }
}

class OffsetCounter extends CounterBase implements Readable {
    let offset: Int;
    @override func value() -> Int { return super.value() + self.offset; }
}

func readValue(x: Readable) -> Int { return x.value(); }

func main() -> Int {
    let item = OffsetCounter(15, 4);
    if (item.value() != 19) { return 1; }
    let view: Readable = item;
    if (readValue(view) != 19) { return 2; }
    let base: CounterBase = item;
    if (base.twice() != 38) { return 3; }
    return 42;
}
