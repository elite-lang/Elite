import inference;
import lib;

func invert(n: Int) -> Int { return n; }
func run(f: Fn(Int, Int)) -> Int { return f(41); }
func run(f: Fn(Bool, Bool)) -> Int { if (f(true)) { return 0; } return 42; }
func tick(n: Int, p: *Int) -> Int { *p = *p + 1; return n + 1; }

func main() -> Int {
    if (run((x: _) => lib.inc(n: x)) != 42) { return 1; }
    if (run((x: _) => twice(x)) != 82) { return 2; }
    if (run((x: _) => @forward(x, missing())) != 42) { return 3; }
    let count = 0;
    let p = &count;
    if (run((x: _) => tick(x, p)) != 42 || count != 1) { return 4; }
    if (run((x: _) => lib.inc(lib.inc(x))) != 43) { return 5; }
    if (run((x: _) => x.inc()) != 42) { return 6; }
    let base: Int = map(1, (x: _) => twice(lib.zero()));
    let add: Fn(Int, Int) = map(40, (x: _) => (y: _) => x + y);
    if (add(base + 2) != 42) { return 7; }
    if (run((x: _) => twice(lib.seed(value: tick(x, p)))) != 42 || count != 2) { return 8; }
    let answer: Int = relay(g: (b: _) => b, f: (a: _) => a);
    if (answer != 42) { return 9; }
    let double: Fn(_, Int) = lib.twice;
    let pair: lib.Pair(Int16, Fn(Int, _)) = lib.Pair(21, (n: _) => double(n));
    let compute = pair.right;
    if (compute(pair.left) != 42) { return 10; }
    let inferred = (x: _) => tick(x, p);
    let viaCall = inferred(41);
    if (viaCall != 42 || count != 3) { return 11; }
    let branchValue: _;
    match count { 3 => { branchValue = viaCall; }, _ => { branchValue = 0; } }
    if (branchValue != 42) { return 12; }
    let first: _;
    let second: _;
    second = branchValue;
    first = second;
    if (first != 42) { return 13; }
    let g: Fn(Int, Int) = (a: Int) => a + 1;
    return run((x: _) => g(x));
}
