#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <unordered_set>

// String values cross the C ABI as borrowed, immutable NUL-terminated bytes.
// Interning keeps returned pointers stable across rehashes and subsequent calls.
extern "C" const char* elite_string_concat(const char* a, const char* b) noexcept {
    static std::mutex lock;
    static std::unordered_set<std::string> pool;
    auto n = std::strlen(a), m = std::strlen(b);
    if (n > INT32_MAX || m > INT32_MAX - n) std::abort();
    std::string result(a, n);
    result.append(b, m);
    std::lock_guard guard(lock);
    return pool.emplace(std::move(result)).first->c_str();
}
