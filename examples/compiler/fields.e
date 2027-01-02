struct Pair { let count: Int; let enabled: Bool; }
func score(x: Int) -> Int { return x; }
func score(x: Bool) -> Int { if (x) { return 2; } return 0; }
func total(@comptime T: Type, value: T) -> Int {
    let result = 0;
    for (field in fields(T)) {
        result += score(field.get(value));
    }
    return result;
}
func main() -> Int { return total(Pair, Pair(40, true)); }
