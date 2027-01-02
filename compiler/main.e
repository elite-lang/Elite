import compiler.driver;
func elite_configure_target() -> Int;

func main() -> Int {
    if (elite_configure_target() != 0) { return 1; }
    return runDriver();
}
