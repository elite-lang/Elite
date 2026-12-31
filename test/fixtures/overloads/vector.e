import syntax Vector;
struct Vec { let x: Int; let y: Int; }
operator <*>(a: Vec, b: Vec) -> Int { return a.x * b.x + a.y * b.y; }
operator %%(x: Int) -> Int { return x * 2; }
func score(x: Vec) -> Int { return x.x; }
