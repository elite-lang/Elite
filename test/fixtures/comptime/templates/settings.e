@comptime if (target.os == Platform.Windows && target.arch == Arch.X86 && target.pointerWidth == 32 && target.abi == ABI.MSVC && target.endian == Endian.Little) {
    @comptime if (build.mode == BuildMode.Debug && build.debug && build.features.contains("trace") && !build.features.contains("tr")) {
        func main() -> Int { return 42; }
    } else { import missing; }
} else { func main() -> Int { return 10; } }
