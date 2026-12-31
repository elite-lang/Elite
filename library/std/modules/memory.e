// IDs never hold a pointer into released storage. Zero is the invalid epoch.
struct ArenaId { let epoch: Int64; let index: Int; }
func invalidArenaId() -> ArenaId { return ArenaId(Int64(0), -1); }

@private func elite_arena_epoch() -> Int64;
func freshArenaEpoch() -> Int64 { return elite_arena_epoch(); }
