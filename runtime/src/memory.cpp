#include "stdlib_api.h"
#include <atomic>
#include <cstdlib>

// Independent of allocation addresses, which can be recycled after reset.
extern "C" int64_t elite_arena_epoch() noexcept {
    static std::atomic<uint64_t> next{1};
    auto id = next.fetch_add(1, std::memory_order_relaxed);
    if (id > INT64_MAX) std::abort();
    return static_cast<int64_t>(id);
}
