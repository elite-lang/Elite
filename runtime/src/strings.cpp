#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE
#endif
#include "stdlib_api.h"
#include <cerrno>
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <unordered_set>

// String values cross the C ABI as borrowed, immutable NUL-terminated bytes.
// Interning keeps returned pointers stable across rehashes and subsequent calls.
static const char* intern(std::string result) {
    static std::mutex lock;
    static std::unordered_set<std::string> pool;
    std::lock_guard guard(lock);
    return pool.emplace(std::move(result)).first->c_str();
}

// The caller checks the range before passing the first byte and count.
extern "C" const char* elite_string_slice(const char* start, int32_t count) noexcept {
    return intern(std::string(start, count));
}

extern "C" const char* elite_string_concat(const char* a, const char* b) noexcept {
    auto n = std::strlen(a), m = std::strlen(b);
    if (n > INT32_MAX || m > INT32_MAX - n) std::abort();
    std::string result(a, n);
    result.append(b, m);
    return intern(std::move(result));
}

extern "C" const char* elite_owned_text(const char* text) noexcept {
    if (!text) return intern({});
    const auto n = std::strlen(text);
    if (n > INT32_MAX) std::abort();
    return elite_string_slice(text, static_cast<int32_t>(n));
}

extern "C" const char* elite_format_int(int32_t value) noexcept {
    return intern(std::to_string(value));
}

static int64_t streamOffset(std::FILE* stream) {
    auto pos = ftello(stream);
    return pos < 0 ? 0 : static_cast<int64_t>(pos);
}

static int32_t hostIoCode() { return errno ? errno : EIO; }

// A null stream selects stdin. Files preserve all bytes
// except embedded NUL, which cannot be represented by an Elite String.
extern "C" const char* elite_read_text(std::FILE* stream, int32_t line, int32_t* status, int32_t* code,
                                      int64_t* offset) noexcept {
    if (!stream) stream = stdin;
    *status = -1;
    *code = 0;
    *offset = streamOffset(stream);
    std::string text;
    for (;;) {
        errno = 0;
        int c = std::fgetc(stream);
        if (c == EOF) {
            if (std::ferror(stream)) {
                *code = hostIoCode();
                *offset = streamOffset(stream);
                return "";
            }
            if (line && text.empty()) {
                *status = 1;
                *offset = streamOffset(stream);
                return "";
            }
            break;
        }
        if (line && c == '\n') {
            if (!text.empty() && text.back() == '\r') text.pop_back();
            break;
        }
        if (!c) {
            *code = EINVAL;
            return "";
        }
        if (text.size() == INT32_MAX) {
            *code = EOVERFLOW;
            *offset = streamOffset(stream);
            return "";
        }
        text.push_back(static_cast<char>(c));
        *offset += 1;
    }
    *status = 0;
    *offset = streamOffset(stream);
    return intern(std::move(text));
}

extern "C" int32_t elite_write_text(std::FILE* stream, const char* text, int32_t newline) noexcept {
    auto* out = stream ? stream : stdout;
    if (std::fputs(text, out) == EOF || (newline && std::fputc('\n', out) == EOF)) return -1;
    return stream ? 0 : std::fflush(out);
}

extern "C" const uint8_t* elite_text_data(const char* text) noexcept {
    return reinterpret_cast<const uint8_t*>(text);
}

extern "C" const char* elite_text_copy(const uint8_t* data, int32_t length) noexcept {
    if (length <= 0) return "";
    return elite_string_slice(reinterpret_cast<const char*>(data), length);
}

// The driver supplies process-lifetime argv storage before entering Elite.
static int32_t argumentCount = 0;
static char** arguments = nullptr;

extern "C" void elite_set_args(int32_t count, char** values) noexcept {
    arguments = values;
    argumentCount = count;
}

extern "C" int32_t elite_arg_count() noexcept { return argumentCount; }

extern "C" const char* elite_arg(int32_t index) noexcept {
    return index >= 0 && index < argumentCount ? arguments[index] : "";
}

extern "C" int32_t elite_write_error(const char* text, int32_t newline) noexcept {
    if (elite_write_text(stderr, text, newline)) return -1;
    return std::fflush(stderr);
}

extern "C" const char* elite_read_chunk(std::FILE* stream, int32_t limit, int32_t* status, int32_t* code,
                                       int64_t* offset) noexcept {
    *status = -1;
    *code = 0;
    *offset = stream ? streamOffset(stream) : 0;
    if (!stream || limit <= 0) {
        *code = EINVAL;
        return "";
    }
    std::string text;
    char buffer[8192];
    while (limit > 0) {
        auto count = static_cast<size_t>(limit);
        if (count > sizeof buffer) count = sizeof buffer;
        errno = 0;
        auto n = std::fread(buffer, 1, count, stream);
        if (std::ferror(stream)) {
            *code = hostIoCode();
            *offset = streamOffset(stream);
            return "";
        }
        if (auto* nul = static_cast<char*>(std::memchr(buffer, 0, n))) {
            *code = EINVAL;
            *offset += static_cast<int64_t>(nul - buffer);
            return "";
        }
        text.append(buffer, n);
        *offset += static_cast<int64_t>(n);
        if (n < count) break;
        limit -= static_cast<int32_t>(n);
    }
    *status = text.empty() ? 1 : 0;
    return intern(std::move(text));
}
