import std.process;

func targetPointerBytes() -> Int {
    if (getEnv("ELITE_TARGET_TRIPLE").value == "") {
        @comptime if (host.pointerWidth == 32) { return 4; } else { return 8; }
    }
    if (getEnv("ELITE_TARGET_POINTER_WIDTH").value == "32") { return 4; }
    return 8;
}

func targetAlignment(width: Int) -> Int {
    if (width == 8 && getEnv("ELITE_TARGET_TRIPLE").value != "" && getEnv("ELITE_TARGET_ARCH").value == "X86"
        && getEnv("ELITE_TARGET_OS").value == "Linux") { return 4; }
    return width;
}
