template Options(config: Tuple(Int, Tuple(Bool, String))) {
    func Self() -> Int {
        @comptime if (config[1][0]) {
            if (config[1][1] == "enabled") { return config[0]; }
        }
        return 0;
    }
}
specialize Get = Options(Tuple(42, Tuple(true, "enabled")));
func main() -> Int { return Get(); }
