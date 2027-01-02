import syntax library.thread;
import std.thread;

func square(x: Int) -> Int { return x * x; }
func twice(x: Int) -> Int { return x + x; }

func main() -> Int {
    parallel {
        let a = square(3);
        let b = square(4);
        let c = twice(4);
    }
    let worker = spawn square(a - 6) else { return 1; };
    let local = a + b + c;
    let remote = join worker;
    return local + remote;
}
