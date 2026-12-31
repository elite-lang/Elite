// Native storage only. The Elite library owns dispatch and state transitions.
#include <atomic>
#include <cstdint>
#include <limits>
#include <unordered_map>

namespace {
using Id = std::int64_t;
using Word = std::int32_t;
struct Slot {
    Word state, config;
    void* methods;
    Id owners = 1;
};

// Receivers are thread-affine. Never recycle a handle after drop or thread exit.
thread_local std::unordered_map<Id, Slot> slots;
std::atomic<Id> nextId{1};
}

extern "C" {
Id slotCreate(Word state, Word config, void* methods) {
    if (!methods) return 0;
    Id id = nextId.load();
    do {
        if (id == std::numeric_limits<Id>::max()) return 0;
    } while (!nextId.compare_exchange_weak(id, id + 1));
    slots.emplace(id, Slot{state, config, methods});
    return id;
}

bool slotAlive(Id id) { return slots.contains(id); }
Id slotOwners(Id id) { return slots.at(id).owners; }
void slotSetOwners(Id id, Id count) { slots.at(id).owners = count; }
Word slotState(Id id) { return slots.at(id).state; }
Word slotConfig(Id id) { return slots.at(id).config; }
void* slotMethods(Id id) { return slots.at(id).methods; }
void slotWrite(Id id, Word state) {
    // A callback may have released its receiver.
    if (auto it = slots.find(id); it != slots.end()) it->second.state = state;
}
void slotDrop(Id id) { slots.erase(id); }
}
