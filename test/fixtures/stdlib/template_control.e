// A selected declaration can reference another selected declaration. The
// other branch deliberately contains an unavailable package and type.
@comptime if (false) {
    import never.loaded;
    func answer() -> Missing { return unavailable(); }
} else {
    func twice(x: Int) -> Int { return x + x; }
}

struct Config { let value: Int; }
template Apply(T: Type, f: Fn(T, T)) {
    func Self(x: T) -> T { return f(x); }
}
template Read(config: Config) {
    func Self() -> Int { return config.value; }
}

specialize Double = Apply(twice);
specialize ReadNumber = Read(Config(21));

func main() -> Int {
    @comptime match target.os {
        Platform.Windows => { return Double(ReadNumber()); },
        _ => {
            @comptime if (target.pointerWidth >= 32) {
                return Double(ReadNumber());
            } else {
                return unavailable();
            }
        }
    }
}
