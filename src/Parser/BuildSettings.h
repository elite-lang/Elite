#pragma once
#include <bit>
#include <cstdlib>
#include <stdexcept>
#include <string>
#include <string_view>

namespace Elite::Sdf {
inline constexpr const char* settingNames[] = {
    "ELITE_TARGET_TRIPLE", "ELITE_TARGET_OS", "ELITE_TARGET_ARCH", "ELITE_TARGET_ABI", "ELITE_TARGET_ENDIAN",
    "ELITE_TARGET_POINTER_WIDTH", "ELITE_BUILD_MODE", "ELITE_BUILD_FEATURES"
};

inline std::string setting(const char* name, std::string fallback = {}) {
    auto value = std::getenv(name);
    return value && *value ? std::string(value) : fallback;
}

// A configured LLVM triple populates these fields before source selection.
// Individual overrides without a triple leave the backend native.
inline std::string buildSetting(std::string_view path) {
    bool target = path.starts_with("target.");
    if (path == "build.mode" || path == "build.debug") {
        auto mode = setting("ELITE_BUILD_MODE", "Release");
        if (mode != "Release" && mode != "Debug") throw std::invalid_argument("Invalid ELITE_BUILD_MODE");
        return "BuildMode." + mode;
    }
    if (!target && !path.starts_with("host.")) return {};
    auto field = path.substr(path.find('.') + 1);
    auto choose = [&](const char* key, std::string native) {
        return target ? setting(key, native) : native;
    };
    if (field == "os") {
#if defined(_WIN32)
        auto os = "Windows";
#elif defined(__APPLE__)
        auto os = "MacOS";
#elif defined(__linux__)
        auto os = "Linux";
#else
        auto os = "Unsupported";
#endif
        return "Platform." + choose("ELITE_TARGET_OS", os);
    }
    if (field == "arch") {
#if defined(__x86_64__) || defined(_M_X64)
        auto arch = "X86_64";
#elif defined(__aarch64__) || defined(_M_ARM64)
        auto arch = "ARM64";
#elif defined(__i386__) || defined(_M_IX86)
        auto arch = "X86";
#elif defined(__riscv)
        auto arch = __riscv_xlen == 32 ? "RV32" : "RV64";
#elif defined(__arm__) || defined(_M_ARM)
        auto arch = "ARM";
#else
        auto arch = "Unsupported";
#endif
        return "Arch." + choose("ELITE_TARGET_ARCH", arch);
    }
    if (field == "abi") {
        auto os = buildSetting(target ? "target.os" : "host.os");
        return "ABI." + choose("ELITE_TARGET_ABI", os == "Platform.Windows" ? "MSVC" :
                              os == "Platform.MacOS" ? "Darwin" : "SysV");
    }
    if (field == "endian")
        return "Endian." + choose("ELITE_TARGET_ENDIAN", std::endian::native == std::endian::little ? "Little" : "Big");
    if (field == "pointerWidth") {
        auto arch = buildSetting(target ? "target.arch" : "host.arch");
        auto width = choose("ELITE_TARGET_POINTER_WIDTH", target && !setting("ELITE_TARGET_ARCH").empty()
            ? (arch == "Arch.X86" || arch == "Arch.ARM" || arch == "Arch.RV32" ? "32" : "64") : std::to_string(sizeof(void*) * 8));
        if (width != "32" && width != "64") throw std::invalid_argument("Invalid ELITE_TARGET_POINTER_WIDTH");
        return width;
    }
    return {};
}
}
