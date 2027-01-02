struct Box { let active: Bool; let point: Point; }
struct Point { let x: Int32; let y: Int; }

func main() -> Int {
    let box = Box(true, Point(20, 22));
    return sum(box.point);
}

func sum(p: Point) -> Int {
    return p.x + p.y;
}
