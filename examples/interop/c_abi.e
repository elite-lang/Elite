struct Pair { let x: Int; let y: Int; }
func change(p: Pair) -> Pair;
@c func bounce(p: Pair) -> Pair { return change(p); }
func plus(x: Int) -> Int { return x + 1; }
func visit(f: CFn(Int, Int), x: Int) -> Int;
func run(f: CFn(Int, Int)) -> Int { return visit(plus, f(2)); }

struct Mixed { let weight: Float; let key: Int; }
struct Large { let data: Mixed; let count: Int64; }
func changeMixed(p: Mixed) -> Mixed;
func changeLarge(p: Large) -> Large;
@c func roundMixed(p: Mixed) -> Mixed { return changeMixed(p); }
@c func roundLarge(p: Large) -> Large { return changeLarge(p); }

func pick() -> CFn(Int, Int);
func callback() -> CFn(Int, Int) { return (x: Int) => x * 3; }
func indirect() -> Int { let f: CFn(Int, Int) = pick(); return f(5); }

func consume(tag: Int, ...) -> Int;
func promotions(s: Int8, u: UInt16, f: Float32) -> Int {
    return consume(7, s, u, true, f, "Elite");
}

func absent(f: CFn(Int, Int)) -> Bool { return f == null; }
func spill(a: Int, b: Int, c: Int, d: Int, e: Int, f: Int, m: Mixed, tail: Float) -> Int;
func pressure() -> Int { return spill(1, 2, 3, 4, 5, 6, Mixed(2.5, 9), 7.5); }

@c func applyMixed(f: CFn(Mixed, Mixed), m: Mixed) -> Mixed { return f(m); }
func getTransform() -> CFn(Mixed, Mixed) { return roundMixed; }
