template Geometry(T: Type) {
    struct Point { let x: T; }
    struct Line { let start: Point; let end: Point; }
    func first(line: Line) -> T { return line.start.x; }
}
specialize G = Geometry(Int);
specialize B = Geometry(Bool);
func main() -> Int {
    let p: G.Point = G.Point(42);
    let q = B.Point(true);
    if (B.first(B.Line(q, q))) { return G.first(G.Line(p, p)); }
    return 0;
}
