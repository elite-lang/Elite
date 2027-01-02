#pragma once

#include "Translater/IRTranslate.h"
#include "Parser/EliteGrammar.h"
#include <filesystem>
#include <string>
#include <vector>

namespace Elite::Build {

struct Snapshot {
    std::filesystem::path root;
    std::filesystem::path entry;
    std::string fingerprint;
    std::vector<std::filesystem::path> inputs;
};

// Long-lived compile session. Disk cache lives under cacheRoot; an empty
// cacheRoot selects <project>/.elite-cache for each entry. Each entry cache
// directory is locked while it is read or published.
class CompileSession {
public:
    explicit CompileSession(std::filesystem::path cacheRoot = {}, bool rebuild = false);

    Snapshot snapshot(const std::filesystem::path& entry) const;
    std::filesystem::path cacheDirectory(const Snapshot&) const;

    // Returns true when the previous successful check still matches.
    bool check(const std::filesystem::path& entry, bool* cacheHit = nullptr);

#ifdef ELITE_HAS_JIT
    std::string llvmIR(const std::filesystem::path& entry, bool* cacheHit = nullptr);
#endif
#ifdef ELITE_LLC
    int build(const std::filesystem::path& entry, const std::filesystem::path& output,
              bool* cacheHit = nullptr);
#endif

    void invalidate();
    std::string status() const;

    unsigned hits() const { return hitCount; }
    unsigned misses() const { return missCount; }

private:
    std::filesystem::path cacheRoot;
    bool rebuild;
    Sdf::Grammar::Parser parser;
    std::string lastCheck;
    std::string lastIRKey;
    std::string lastIR;
    unsigned hitCount = 0;
    unsigned missCount = 0;

    void note(bool hit);
    std::filesystem::path resolveCacheRoot(const std::filesystem::path& root) const;
    int cacheLockDepth = 0;
    friend struct SessionCacheLock;
};

struct SessionCacheLock;

std::string sha256File(const std::filesystem::path&);
std::string sha256Text(std::string_view);

}
