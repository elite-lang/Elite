import shapes;

struct Sample { let value: Int; let valid: Bool; }

let Grid = shapes.matrix(Sample, 0, 1 + 1);

func diagonal(grid: Grid) -> shapes.firstField(Sample) {
    return grid[0, 0] + grid[1, 1];
}

func main() -> Int {
    let grid: Grid = [[20, 0], [0, 22]];
    return diagonal(grid);
}
