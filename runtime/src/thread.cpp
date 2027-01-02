// For native modules whose code remains loaded through thread teardown.
// Do not register callbacks from transient JIT engines here.
#include <atomic>
#include <cstdint>
#include <map>
#include <memory>
#include <thread>
#include "stdlib_api.h"

extern "C" void* elite_thread_local(void* (*create)(), void (*destroy)(void*)) {
    struct Local {
        void* value;
        void (*release)(void*);
        ~Local() { release(value); }
    };
    static thread_local std::map<decltype(create), Local> locals;
    auto it = locals.find(create);
    if (it != locals.end()) return it->second.value;
    return locals.try_emplace(create, create(), destroy).first->second.value;
}

extern "C" int64_t elite_next_id() {
    static std::atomic<int64_t> next{1};
    auto id = next.load(std::memory_order_relaxed);
    do {
        if (id == INT64_MAX) return 0;
    } while (!next.compare_exchange_weak(id, id + 1, std::memory_order_relaxed));
    return id;
}

// The caller keeps the argument alive through join. A null return guarantees
// that no callback ran, so the caller may perform the work synchronously.
extern "C" void* elite_thread_start(void (*run)(void*), void* arg) noexcept {
    try {
        return new std::thread(run, arg);
    } catch (...) {
        return nullptr;
    }
}

extern "C" void elite_thread_join(void* handle) noexcept {
    std::unique_ptr<std::thread> worker(static_cast<std::thread*>(handle));
    if (worker) worker->join();
}
