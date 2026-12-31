import syntax library.oo;
import library.oo.views;

interface Readable { func value() -> Int; }
interface Adjustable { func add(n: Int) -> Void; }

class CounterBase implements Readable {
    let count: Int;
    func value() -> Int { return self.count; }
    func twice() -> Int { return self.value() * 2; }
}

class OffsetCounter extends CounterBase implements Adjustable, Readable {
    let offset: Int;
    @override func value() -> Int { return super.value() + self.offset; }
    func add(n: Int) -> Void { self.count = self.count + n; }
}

func readValue(x: Readable) -> Int { return x.value(); }
func main() -> Int {
    let item = OffsetCounter(15, 4);
    let base: CounterBase = item;
    let writer: Adjustable = item;
    writer.add(2);
    if (readValue(base) != 21) { return 1; }
    return base.twice();
}
