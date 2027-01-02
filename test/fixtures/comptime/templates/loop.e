template Sum(values: [Int; 3]) {
    func Self() -> Int {
        let result = 0;
        @comptime for (x in values) {
            @comptime for (y in [1, 2]) {
                result += x * y;
            }
        }
        return result;
    }
}
specialize Total = Sum([2, 4, 8]);
func main() -> Int { return Total(); }
