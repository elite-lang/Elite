#include "Parser/BuildSettings.h"
#include "CompileSession.h"
#include "ImportPaths.h"
#include "Translater/SourcePackages.h"
#include "Elite/ELP/Package.h"
#ifdef ELITE_HAS_JIT
#include "CodeGen/Entry.h"
#include "Elite/CodeGen/CodeGen.h"
#endif
#ifdef ELITE_LLC
#include "stdlib_api.h"
#endif
#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <iterator>
#include <memory>
#include <regex>
#include <set>
#include <sstream>
#include <stdexcept>
#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <process.h>
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>
#endif

namespace Elite::Build {
namespace fs = std::filesystem;

namespace {

constexpr std::string_view cacheFormat = "elite-cache-v1";

std::string readFile(const fs::path& path) {
    std::ifstream input(path, std::ios::binary);
    if (!input) throw std::runtime_error("Cannot open " + path.string());
    return std::string(std::istreambuf_iterator<char>(input), {});
}

void writeFile(const fs::path& path, std::string_view text) {
    fs::create_directories(path.parent_path());
    auto temporary = path.parent_path() /
        (path.filename().string() + "." + std::to_string(
#ifdef _WIN32
            _getpid()
#else
            getpid()
#endif
        ) + ".tmp");
    {
        std::ofstream output(temporary, std::ios::binary | std::ios::trunc);
        if (!output) throw std::runtime_error("Cannot write " + temporary.string());
        output << text;
    }
    fs::rename(temporary, path);
}

class CacheLock {
public:
    explicit CacheLock(const fs::path& directory) {
        fs::create_directories(directory);
#ifdef _WIN32
        auto file = directory / "lock";
        handle = CreateFileW(file.wstring().c_str(), GENERIC_READ | GENERIC_WRITE,
                             FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_ALWAYS,
                             FILE_ATTRIBUTE_NORMAL, nullptr);
        if (handle == INVALID_HANDLE_VALUE)
            throw std::runtime_error("Cannot open cache lock " + file.string());
        OVERLAPPED overlapped{};
        if (!LockFileEx(handle, LOCKFILE_EXCLUSIVE_LOCK, 0, 1, 0, &overlapped))
            throw std::runtime_error("Cannot lock cache " + directory.string());
#else
        auto file = directory / "lock";
        fd = ::open(file.c_str(), O_CREAT | O_RDWR, 0644);
        if (fd < 0) throw std::runtime_error("Cannot open cache lock " + file.string());
        if (flock(fd, LOCK_EX) != 0) throw std::runtime_error("Cannot lock cache " + directory.string());
#endif
    }

    CacheLock(const CacheLock&) = delete;
    CacheLock& operator=(const CacheLock&) = delete;

    ~CacheLock() {
#ifdef _WIN32
        if (handle != INVALID_HANDLE_VALUE) {
            OVERLAPPED overlapped{};
            UnlockFileEx(handle, 0, 1, 0, &overlapped);
            CloseHandle(handle);
        }
#else
        if (fd >= 0) {
            flock(fd, LOCK_UN);
            ::close(fd);
        }
#endif
    }

private:
#ifdef _WIN32
    HANDLE handle = INVALID_HANDLE_VALUE;
#else
    int fd = -1;
#endif
};

bool cacheKeyMatches(const fs::path& keyPath, const std::string& fingerprint) {
    return fs::is_regular_file(keyPath) && readFile(keyPath) == fingerprint;
}

std::unique_ptr<CacheLock> heldCacheLock;

} // namespace

struct SessionCacheLock {
    CompileSession& session;
    SessionCacheLock(CompileSession& session, const fs::path& directory) : session(session) {
        if (session.cacheLockDepth++ == 0)
            heldCacheLock = std::make_unique<CacheLock>(directory);
    }
    ~SessionCacheLock() {
        if (--session.cacheLockDepth == 0) heldCacheLock.reset();
    }
};

namespace {

// Compact SHA-256. Cache keys need collision resistance across source edits.
struct Sha256 {
    std::uint32_t state[8] = {
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    };
    std::uint64_t bits = 0;
    std::uint8_t buffer[64]{};
    std::size_t used = 0;

    static std::uint32_t rotr(std::uint32_t value, int bits) {
        return (value >> bits) | (value << (32 - bits));
    }

    void compress(const std::uint8_t* block) {
        static constexpr std::uint32_t k[64] = {
            0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
            0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
            0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
            0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
            0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
            0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
            0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
            0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
        };
        std::uint32_t w[64];
        for (int i = 0; i < 16; ++i) {
            w[i] = (std::uint32_t(block[i * 4]) << 24) | (std::uint32_t(block[i * 4 + 1]) << 16) |
                   (std::uint32_t(block[i * 4 + 2]) << 8) | std::uint32_t(block[i * 4 + 3]);
        }
        for (int i = 16; i < 64; ++i) {
            auto s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
            auto s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16] + s0 + w[i - 7] + s1;
        }
        auto a = state[0], b = state[1], c = state[2], d = state[3];
        auto e = state[4], f = state[5], g = state[6], h = state[7];
        for (int i = 0; i < 64; ++i) {
            auto S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
            auto ch = (e & f) ^ (~e & g);
            auto t1 = h + S1 + ch + k[i] + w[i];
            auto S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
            auto maj = (a & b) ^ (a & c) ^ (b & c);
            auto t2 = S0 + maj;
            h = g; g = f; f = e; e = d + t1;
            d = c; c = b; b = a; a = t1 + t2;
        }
        state[0] += a; state[1] += b; state[2] += c; state[3] += d;
        state[4] += e; state[5] += f; state[6] += g; state[7] += h;
    }

    void update(std::string_view data) {
        bits += std::uint64_t(data.size()) * 8;
        auto* bytes = reinterpret_cast<const std::uint8_t*>(data.data());
        auto left = data.size();
        if (used) {
            auto take = std::min(left, 64 - used);
            std::copy(bytes, bytes + take, buffer + used);
            used += take;
            bytes += take;
            left -= take;
            if (used == 64) {
                compress(buffer);
                used = 0;
            }
        }
        while (left >= 64) {
            compress(bytes);
            bytes += 64;
            left -= 64;
        }
        if (left) {
            std::copy(bytes, bytes + left, buffer);
            used = left;
        }
    }

    std::string finish() {
        buffer[used++] = 0x80;
        if (used > 56) {
            while (used < 64) buffer[used++] = 0;
            compress(buffer);
            used = 0;
        }
        while (used < 56) buffer[used++] = 0;
        for (int i = 7; i >= 0; --i) buffer[used++] = std::uint8_t(bits >> (i * 8));
        compress(buffer);
        std::ostringstream out;
        out << std::hex;
        for (auto word : state) {
            for (int shift = 28; shift >= 0; shift -= 4)
                out << ((word >> shift) & 0xf);
        }
        return out.str();
    }
};

std::string hexDigest(std::string_view text) {
    Sha256 hash;
    hash.update(text);
    return hash.finish();
}

bool packageDirectory(const fs::path& path) {
    if (!fs::is_directory(path)) return false;
    for (const auto& entry : fs::directory_iterator(path)) {
        if (entry.path().extension() == ".e" && !entry.is_symlink() && entry.is_regular_file())
            return true;
    }
    return false;
}

std::vector<fs::path> directoryFiles(const fs::path& path, std::string_view suffix) {
    std::vector<fs::path> files;
    if (!fs::is_directory(path)) return files;
    for (const auto& entry : fs::directory_iterator(path)) {
        if (entry.path().extension() == suffix && !entry.is_symlink() && entry.is_regular_file())
            files.push_back(entry.path());
    }
    std::sort(files.begin(), files.end());
    return files;
}

std::string compilerIdentity() {
    std::error_code error;
    auto self = fs::canonical("/proc/self/exe", error);
    if (error) return "unknown-compiler";
    return sha256File(self);
}

} // namespace

std::string sha256Text(std::string_view text) { return hexDigest(text); }

std::string sha256File(const fs::path& path) {
    return hexDigest(readFile(path));
}

CompileSession::CompileSession(fs::path cacheRoot, bool rebuild, int level)
    : cacheRoot(std::move(cacheRoot)), rebuild(rebuild), level(level), parser(Sdf::eliteParser()) {}

void CompileSession::note(bool hit) {
    if (hit) ++hitCount;
    else ++missCount;
    if (std::getenv("ELITE_CACHE_LOG"))
        std::cerr << (hit ? "cache hit\n" : "cache miss\n");
}

fs::path CompileSession::resolveCacheRoot(const fs::path& root) const {
    if (!cacheRoot.empty()) return fs::absolute(cacheRoot);
    return root / ".elite-cache";
}

fs::path CompileSession::cacheDirectory(const Snapshot& snapshot) const {
    auto key = sha256Text(snapshot.entry.generic_string());
    return resolveCacheRoot(snapshot.root) / key.substr(0, 16);
}

Snapshot CompileSession::snapshot(const fs::path& entryPath) const {
    Snapshot snapshot;
    snapshot.entry = fs::canonical(entryPath);
    snapshot.root = Translater::importRoot(snapshot.entry);
    auto directory = fs::is_directory(snapshot.entry) ? snapshot.entry : snapshot.entry.parent_path();
    auto packageParent = directory == snapshot.root ? snapshot.root : directory.parent_path();

    std::set<fs::path> seen;
    std::ostringstream manifest;
    manifest << cacheFormat << '\n'
             << "compiler " << compilerIdentity() << '\n'
             << "root " << snapshot.root.generic_string() << '\n'
             << "entry " << snapshot.entry.generic_string() << '\n'
             << "level " << level << '\n';

    for (auto key : Sdf::settingNames) {
        auto value = Sdf::setting(key);
        manifest << key << ' ' << value.size() << ':' << value << '\n';
    }

    auto addFile = [&](const fs::path& file) {
        auto canonical = fs::canonical(file);
        if (!seen.insert(canonical).second) return false;
        snapshot.inputs.push_back(canonical);
        manifest << "file " << canonical.lexically_relative(snapshot.root).generic_string()
                 << ' ' << sha256File(canonical) << '\n';
        return true;
    };

    auto locate = [&](const fs::path& local, const std::string& name) -> fs::path {
        static const std::regex valid(R"([a-zA-Z_][a-zA-Z_0-9]*(\.[a-zA-Z_][a-zA-Z_0-9]*)*)");
        if (!std::regex_match(name, valid)) return {};
        auto relative = name;
        std::replace(relative.begin(), relative.end(), '.', '/');
        for (const auto& base : Imports::searchPaths(snapshot.root, local, packageParent, name)) {
            for (auto suffix : {".e", "", ".elp"}) {
                auto file = base / (relative + suffix);
                if (*suffix ? !fs::is_regular_file(file) : !packageDirectory(file)) continue;
                auto resolved = fs::canonical(file);
                if (*resolved.lexically_relative(snapshot.root).begin() == "..")
                    return {};
                return resolved;
            }
        }
        return {};
    };

    std::vector<fs::path> pending{snapshot.entry};
    auto enqueue = [&](const fs::path& path) {
        if (!path.empty()) pending.push_back(path);
    };

    while (!pending.empty()) {
        auto current = pending.back();
        pending.pop_back();
        if (fs::is_directory(current)) {
            for (auto& grammar : directoryFiles(current, ".sdf3")) addFile(grammar);
            for (auto& source : directoryFiles(current, ".e")) enqueue(source);
            continue;
        }
        if (current.extension() == ".elp") {
            if (!addFile(current)) continue;
            auto package = ELP::Package::open(current);
            for (const auto& dependency : package.dependencies()) {
                auto found = locate(current.parent_path(), dependency);
                if (found.empty())
                    manifest << "missing " << current.generic_string() << ' ' << dependency << '\n';
                else enqueue(found);
            }
            continue;
        }
        if (current.extension() != ".e" || !addFile(current)) continue;
        auto text = readFile(current);
        for (const auto& imported : Sdf::packageImports(text)) {
            if (imported == "std" || imported.starts_with("std.")) continue;
            auto found = locate(current.parent_path(), imported);
            if (found.empty())
                manifest << "missing " << current.generic_string() << ' ' << imported << '\n';
            else enqueue(found);
        }
        auto grammarDir = current.parent_path();
        for (auto& grammar : directoryFiles(grammarDir, ".sdf3")) addFile(grammar);
    }

    std::sort(snapshot.inputs.begin(), snapshot.inputs.end());
    snapshot.fingerprint = sha256Text(manifest.str());
    return snapshot;
}

bool CompileSession::check(const fs::path& entry, bool* cacheHit) {
    for (int attempt = 0; attempt < 4; ++attempt) {
        auto snap = snapshot(entry);
        SessionCacheLock lock(*this, cacheDirectory(snap));
        snap = snapshot(entry);
        auto directory = cacheDirectory(snap);
        auto marker = directory / "check";
        bool hit = !rebuild && lastCheck == snap.fingerprint;
        if (!hit && !rebuild && cacheKeyMatches(marker, snap.fingerprint))
            hit = cacheKeyMatches(marker, snapshot(entry).fingerprint);
        if (hit) {
            if (cacheHit) *cacheHit = true;
            note(true);
            lastCheck = snap.fingerprint;
            return true;
        }
        IR::IRContext context;
        Translater::compileSource(context, snap.entry, parser);
        if (snapshot(entry).fingerprint != snap.fingerprint) continue;
        writeFile(marker, snap.fingerprint);
        lastCheck = snap.fingerprint;
        if (cacheHit) *cacheHit = false;
        note(false);
        return true;
    }
    throw std::runtime_error("Sources changed during check");
}

#ifdef ELITE_HAS_JIT
std::string CompileSession::llvmIR(const fs::path& entry, bool* cacheHit) {
    for (int attempt = 0; attempt < 4; ++attempt) {
        auto snap = snapshot(entry);
        SessionCacheLock lock(*this, cacheDirectory(snap));
        snap = snapshot(entry);
        auto directory = cacheDirectory(snap);
        auto irPath = directory / "program.ll";
        auto keyPath = directory / "fingerprint";
        bool hit = !rebuild && lastIRKey == snap.fingerprint && !lastIR.empty();
        if (!hit && !rebuild && fs::is_regular_file(irPath) && cacheKeyMatches(keyPath, snap.fingerprint)) {
            lastIR = readFile(irPath);
            hit = cacheKeyMatches(keyPath, snap.fingerprint) &&
                  snapshot(entry).fingerprint == snap.fingerprint;
            if (hit) lastIRKey = snap.fingerprint;
        }
        if (hit) {
            if (cacheHit) *cacheHit = true;
            note(true);
            return lastIR;
        }

        IR::IRContext context;
        auto modules = Translater::compileSource(context, snap.entry, parser);
        auto [root, dependencies] = CodeGen::selectProgram(snap.entry, modules, true, true, snap.root);
        auto ir = CodeGen::emitIR(*root, dependencies, std::max(level, 0));
        if (snapshot(entry).fingerprint != snap.fingerprint) continue;
        writeFile(irPath, ir);
        writeFile(directory / "check", snap.fingerprint);
        std::error_code ignored;
        fs::remove(directory / "program.o", ignored);
        writeFile(keyPath, snap.fingerprint);
        lastIR = std::move(ir);
        lastIRKey = snap.fingerprint;
        lastCheck = snap.fingerprint;
        if (cacheHit) *cacheHit = false;
        note(false);
        return lastIR;
    }
    throw std::runtime_error("Sources changed during compilation");
}
#endif

#ifdef ELITE_LLC
int CompileSession::build(const fs::path& entry, const fs::path& output, bool* cacheHit) {
    for (int attempt = 0; attempt < 4; ++attempt) {
        auto snap = snapshot(entry);
        SessionCacheLock lock(*this, cacheDirectory(snap));
        bool irHit = false;
        auto ir = llvmIR(entry, &irHit);
        snap = snapshot(entry);
        auto directory = cacheDirectory(snap);
        auto object = directory / "program.o";
        auto destination = fs::absolute(output);
        auto outputKey = sha256Text(destination.generic_string()).substr(0, 16);
        auto stamp = directory / ("output-" + outputKey);
        auto digest = directory / ("digest-" + outputKey);
        auto keyPath = directory / "fingerprint";
        // A user-supplied linker can depend on a changing sysroot or runtime.
        // Reuse the target object, but always relink foreign executables.
        bool hit = (Sdf::setting("ELITE_TARGET_TRIPLE").empty() || destination.extension() == ".o" ||
                    destination.extension() == ".obj") && irHit && fs::is_regular_file(object) && fs::is_regular_file(destination) &&
                   cacheKeyMatches(stamp, snap.fingerprint) && cacheKeyMatches(keyPath, snap.fingerprint) &&
                   cacheKeyMatches(digest, sha256File(destination));
        if (hit) {
            if (cacheHit) *cacheHit = true;
            return 0;
        }

        if (!fs::is_regular_file(object) || !irHit || !cacheKeyMatches(keyPath, snap.fingerprint)) {
            if (elite_emit_object(ir.c_str(), object.c_str(), level)) return 1;
        }
        if (snapshot(entry).fingerprint != snap.fingerprint) continue;
        if (elite_link_executable(object.c_str(), destination.c_str())) return 1;
        writeFile(stamp, snap.fingerprint);
        writeFile(digest, sha256File(destination));
        if (cacheHit) *cacheHit = false;
        return 0;
    }
    throw std::runtime_error("Sources changed during build");
}
#endif

void CompileSession::invalidate() {
    lastCheck.clear();
    lastIRKey.clear();
    lastIR.clear();
    rebuild = true;
}

std::string CompileSession::status() const {
    std::ostringstream out;
    out << "hits " << hitCount << " misses " << missCount;
    if (!lastIRKey.empty()) out << " ir " << lastIRKey.substr(0, 12);
    else if (!lastCheck.empty()) out << " check " << lastCheck.substr(0, 12);
    return out.str();
}

}
