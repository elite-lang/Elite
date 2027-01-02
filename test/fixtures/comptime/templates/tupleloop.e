func main() -> Int {
    let total = 0;
    @comptime for (v in Tuple(40, true)) {
        @comptime if (v == v) { total += 21; }
    }
    return total;
}
