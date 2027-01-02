@comptime for (id in [1, 2]) {
    @comptime if (id == 1) { func one() -> Int { return id; } }
    @comptime if (id == 2) { func two() -> Int { return id; } }
}
func main() -> Int { return one() * 40 + two(); }
