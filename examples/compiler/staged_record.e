struct Point { let x: Int; let y: Int; }
struct Item { let pt: Point; let active: Bool; }

@comptime func makeItem(n: Int) -> Item {
    let pt = Point(n, n + 2);
    return Item(pt, n > 0);
}

func total(item: Item) -> Int {
    if (item.active) { return item.pt.x + item.pt.y; }
    return 0;
}

func main() -> Int {
    let item = $(makeItem(20));
    return total(item);
}
