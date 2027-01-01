#include "stdlib_api.h"
#include <chrono>

extern "C" int64_t elite_unix_seconds() noexcept {
    auto now = std::chrono::system_clock::now().time_since_epoch();
    return std::chrono::duration_cast<std::chrono::seconds>(now).count();
}

extern "C" int64_t elite_unix_millis() noexcept {
    auto now = std::chrono::system_clock::now().time_since_epoch();
    return std::chrono::duration_cast<std::chrono::milliseconds>(now).count();
}

extern "C" int64_t elite_monotonic_millis() noexcept {
    auto now = std::chrono::steady_clock::now().time_since_epoch();
    return std::chrono::duration_cast<std::chrono::milliseconds>(now).count();
}
