enum Platform { Windows, MacOS, Linux }
template FileSystem(os: Platform) {
    @comptime if (os == Platform.Windows) {
        struct Handle { let value: Int; }
    } else {
        struct Handle { let fd: Int; }
    }
    func read(h: Handle) -> Int {
        @comptime match os {
            Platform.Windows => { return h.value; },
            _ => { return h.fd; }
        }
    }
}
specialize Win = FileSystem(Platform.Windows);
specialize Unix = FileSystem(Platform.Linux);
func main() -> Int {
    return Win.read(Win.Handle(20)) + Unix.read(Unix.Handle(22));
}
