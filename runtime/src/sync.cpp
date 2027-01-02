#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <mutex>
#include <thread>
#include "stdlib_api.h"

namespace {

thread_local int32_t heldLocks = 0;

[[noreturn]] void fail(const char* message) {
    std::fprintf(stderr, "%s\n", message);
    std::abort();
}

struct Mutex {
    std::mutex mu;
    std::condition_variable ready;
    int32_t value = 0;
    std::atomic<int32_t> refs{1};
    std::thread::id owner{};
    bool locked = false;
};

struct Atomic {
    std::atomic<int32_t> value{0};
    std::atomic<int32_t> refs{1};
};

struct Cond {
    std::mutex mu;
    std::condition_variable cv;
    std::atomic<int32_t> refs{1};
};

struct Channel {
    std::mutex mu;
    std::condition_variable changed;
    std::deque<int32_t> items;
    int32_t capacity = 1;
    bool closed = false;
    std::atomic<int32_t> refs{1};
};

Mutex* asMutex(void* handle) {
    if (!handle) fail("invalid mutex");
    return static_cast<Mutex*>(handle);
}

Atomic* asAtomic(void* handle) {
    if (!handle) fail("invalid atomic");
    return static_cast<Atomic*>(handle);
}

Cond* asCond(void* handle) {
    if (!handle) fail("invalid condition variable");
    return static_cast<Cond*>(handle);
}

Channel* asChannel(void* handle) {
    if (!handle) fail("invalid channel");
    return static_cast<Channel*>(handle);
}

void retain(std::atomic<int32_t>& refs) {
    refs.fetch_add(1, std::memory_order_relaxed);
}

template <typename T>
void release(T* object) {
    if (object->refs.fetch_sub(1, std::memory_order_acq_rel) == 1) delete object;
}

}  // namespace

extern "C" void elite_sync_fail(const char* message) noexcept {
    fail(message ? message : "synchronization failure");
}

extern "C" int32_t elite_sync_held() noexcept {
    return heldLocks;
}

extern "C" void elite_thread_sleep(int64_t millis) noexcept {
    if (millis <= 0) return;
    std::this_thread::sleep_for(std::chrono::milliseconds(millis));
}

extern "C" void* elite_mutex_create(int32_t initial) noexcept {
    auto* mutex = new Mutex;
    mutex->value = initial;
    return mutex;
}

extern "C" void elite_mutex_retain(void* handle) noexcept {
    retain(asMutex(handle)->refs);
}

extern "C" void elite_mutex_release(void* handle) noexcept {
    auto* mutex = asMutex(handle);
    if (mutex->refs.load(std::memory_order_acquire) == 1 && mutex->locked)
        fail("mutex released while locked");
    release(mutex);
}

extern "C" void elite_mutex_lock(void* handle) noexcept {
    auto* mutex = asMutex(handle);
    auto self = std::this_thread::get_id();
    std::unique_lock<std::mutex> lock(mutex->mu);
    if (mutex->locked && mutex->owner == self) fail("mutex already held by this thread");
    mutex->ready.wait(lock, [&] { return !mutex->locked; });
    mutex->locked = true;
    mutex->owner = self;
    heldLocks += 1;
}

extern "C" int32_t elite_mutex_trylock(void* handle) noexcept {
    auto* mutex = asMutex(handle);
    auto self = std::this_thread::get_id();
    std::lock_guard<std::mutex> lock(mutex->mu);
    if (mutex->locked) {
        if (mutex->owner == self) fail("mutex already held by this thread");
        return 0;
    }
    mutex->locked = true;
    mutex->owner = self;
    heldLocks += 1;
    return 1;
}

extern "C" void elite_mutex_unlock(void* handle) noexcept {
    auto* mutex = asMutex(handle);
    auto self = std::this_thread::get_id();
    {
        std::lock_guard<std::mutex> lock(mutex->mu);
        if (!mutex->locked || mutex->owner != self) fail("mutex unlock without ownership");
        mutex->locked = false;
        mutex->owner = {};
        if (heldLocks > 0) heldLocks -= 1;
    }
    mutex->ready.notify_one();
}

extern "C" int32_t elite_mutex_get(void* handle) noexcept {
    auto* mutex = asMutex(handle);
    std::lock_guard<std::mutex> lock(mutex->mu);
    if (!mutex->locked || mutex->owner != std::this_thread::get_id())
        fail("mutex get without ownership");
    return mutex->value;
}

extern "C" void elite_mutex_set(void* handle, int32_t value) noexcept {
    auto* mutex = asMutex(handle);
    std::lock_guard<std::mutex> lock(mutex->mu);
    if (!mutex->locked || mutex->owner != std::this_thread::get_id())
        fail("mutex set without ownership");
    mutex->value = value;
}

extern "C" void* elite_atomic_create(int32_t initial) noexcept {
    auto* atomic = new Atomic;
    atomic->value.store(initial, std::memory_order_seq_cst);
    return atomic;
}

extern "C" void elite_atomic_retain(void* handle) noexcept {
    retain(asAtomic(handle)->refs);
}

extern "C" void elite_atomic_release(void* handle) noexcept {
    release(asAtomic(handle));
}

extern "C" int32_t elite_atomic_load(void* handle) noexcept {
    return asAtomic(handle)->value.load(std::memory_order_seq_cst);
}

extern "C" void elite_atomic_store(void* handle, int32_t value) noexcept {
    asAtomic(handle)->value.store(value, std::memory_order_seq_cst);
}

extern "C" int32_t elite_atomic_fetch_add(void* handle, int32_t delta) noexcept {
    return asAtomic(handle)->value.fetch_add(delta, std::memory_order_seq_cst);
}

extern "C" void* elite_cond_create() noexcept {
    return new Cond;
}

extern "C" void elite_cond_retain(void* handle) noexcept {
    retain(asCond(handle)->refs);
}

extern "C" void elite_cond_release(void* handle) noexcept {
    release(asCond(handle));
}

extern "C" void elite_cond_wait(void* condHandle, void* mutexHandle) noexcept {
    auto* cond = asCond(condHandle);
    auto* mutex = asMutex(mutexHandle);
    auto self = std::this_thread::get_id();
    {
        std::lock_guard<std::mutex> lock(mutex->mu);
        if (!mutex->locked || mutex->owner != self) fail("condition wait without mutex ownership");
    }
    std::unique_lock<std::mutex> condLock(cond->mu);
    {
        std::lock_guard<std::mutex> lock(mutex->mu);
        mutex->locked = false;
        mutex->owner = {};
        if (heldLocks > 0) heldLocks -= 1;
    }
    mutex->ready.notify_one();
    cond->cv.wait(condLock);
    condLock.unlock();
    elite_mutex_lock(mutexHandle);
}

extern "C" void elite_cond_notify(void* handle) noexcept {
    auto* cond = asCond(handle);
    std::lock_guard<std::mutex> lock(cond->mu);
    cond->cv.notify_one();
}

extern "C" void elite_cond_notify_all(void* handle) noexcept {
    auto* cond = asCond(handle);
    std::lock_guard<std::mutex> lock(cond->mu);
    cond->cv.notify_all();
}

extern "C" void* elite_channel_create(int32_t capacity) noexcept {
    if (capacity <= 0) fail("channel capacity must be positive");
    auto* channel = new Channel;
    channel->capacity = capacity;
    return channel;
}

extern "C" void elite_channel_retain(void* handle) noexcept {
    retain(asChannel(handle)->refs);
}

extern "C" void elite_channel_release(void* handle) noexcept {
    release(asChannel(handle));
}

extern "C" int32_t elite_channel_send(void* handle, int32_t value) noexcept {
    auto* channel = asChannel(handle);
    std::unique_lock<std::mutex> lock(channel->mu);
    channel->changed.wait(lock, [&] {
        return channel->closed || static_cast<int32_t>(channel->items.size()) < channel->capacity;
    });
    if (channel->closed) return 0;
    channel->items.push_back(value);
    lock.unlock();
    channel->changed.notify_all();
    return 1;
}

extern "C" int32_t elite_channel_recv(void* handle, int32_t* value) noexcept {
    auto* channel = asChannel(handle);
    std::unique_lock<std::mutex> lock(channel->mu);
    channel->changed.wait(lock, [&] { return channel->closed || !channel->items.empty(); });
    if (channel->items.empty()) return 0;
    if (value) *value = channel->items.front();
    channel->items.pop_front();
    lock.unlock();
    channel->changed.notify_all();
    return 1;
}

extern "C" void elite_channel_close(void* handle) noexcept {
    auto* channel = asChannel(handle);
    {
        std::lock_guard<std::mutex> lock(channel->mu);
        channel->closed = true;
    }
    channel->changed.notify_all();
}
