import std.memory;

struct Node { let value: Int; let left: ArenaId; let right: ArenaId; }
specialize Nodes = std.Arena(Node);

func main() -> Int {
    let nodes = makeNodes();
    let none = invalidArenaId();
    let left = nodes.create(Node(19, none, none));
    let right = nodes.create(Node(23, none, none));
    let parent = nodes.create(Node(0, left, right));
    let empty = Node(0, none, none);
    let root = nodes.getOr(parent, empty);
    let sum = nodes.getOr(root.left, empty).value + nodes.getOr(root.right, empty).value;
    nodes.reset();
    if (nodes.contains(parent)) { return 1; }
    return sum;
}
