#include "stdlib_api.h"
#include <atomic>
#include <cerrno>
#include <bit>
#include <charconv>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <new>
#include <string>

namespace {
static_assert(std::endian::native == std::endian::little);
struct alignas(8) Header { std::atomic<uint64_t> refs{1}; };
static_assert(sizeof(Header) == 8);

// Construct directly in the final storage, including for concatenation.
char* allocate(EliteString& out, uint32_t n) {
    if (n <= 14) {
        out.bits = (n << 1) | 1;
        return reinterpret_cast<char*>(&out) + 1;
    }
    auto* memory = ::operator new(sizeof(Header) + n + 1);
    auto* owner = new(memory) Header;
    out = {reinterpret_cast<uintptr_t>(owner), n};
    return reinterpret_cast<char*>(owner + 1);
}
}

extern "C" void elite_string_retain(uintptr_t bits) noexcept {
    if (!bits || (bits & 3)) return;
    auto* owner = reinterpret_cast<Header*>(bits);
    if (owner->refs.fetch_add(1, std::memory_order_relaxed) == UINT64_MAX) std::abort();
}

extern "C" void elite_string_release(uintptr_t bits) noexcept {
    if (!bits || (bits & 3)) return;
    auto* owner = reinterpret_cast<Header*>(bits);
    if (owner->refs.fetch_sub(1, std::memory_order_acq_rel) == 1) {
        owner->~Header();
        ::operator delete(owner);
    }
}

extern "C" EliteString elite_string_slice(const char* start, int32_t count) noexcept {
    if (count < 0) std::abort();
    EliteString result;
    auto* dst = allocate(result, count);
    if (count) std::memcpy(dst, start, count);
    dst[count] = 0;
    return result;
}

extern "C" EliteString elite_string_concat(const char* a, int32_t n, const char* b, int32_t m) noexcept {
    if (n < 0 || m < 0 || n > INT32_MAX - m) std::abort();
    EliteString result;
    auto* dst = allocate(result, n + m);
    std::memcpy(dst, a, n);
    std::memcpy(dst + n, b, m);
    dst[n + m] = 0;
    return result;
}

// A C caller cannot borrow an inline result in a returning stack frame.
extern "C" const char* elite_string_export(const char* data) noexcept {
    auto n = std::strlen(data) + 1;
    auto* copy = static_cast<char*>(std::malloc(n));
    if (!copy) std::abort();
    return static_cast<char*>(std::memcpy(copy, data, n));
}

extern "C" void elite_string_free(const char* data) noexcept {
    std::free(const_cast<char*>(data));
}

extern "C" EliteString elite_format_int(int32_t value) noexcept {
    char bytes[12];
    auto end = std::to_chars(bytes, bytes + sizeof bytes, value).ptr;
    return elite_string_slice(bytes, static_cast<int32_t>(end - bytes));
}

static int64_t streamOffset(std::FILE* stream) {
#ifdef _WIN32
    auto pos = _ftelli64(stream);
#else
    auto pos = ftello(stream);
#endif
    return pos < 0 ? 0 : static_cast<int64_t>(pos);
}

static int32_t hostIoCode() { return errno ? errno : EIO; }

// A null stream selects stdin. Files preserve all bytes
// except embedded NUL, which cannot be represented by an Elite String.
extern "C" EliteString elite_read_text(std::FILE* stream, int32_t line, int32_t* status, int32_t* code,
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
                return {};
            }
            if (line && text.empty()) {
                *status = 1;
                *offset = streamOffset(stream);
                return {};
            }
            break;
        }
        if (line && c == '\n') {
            if (!text.empty() && text.back() == '\r') text.pop_back();
            break;
        }
        if (!c) {
            *code = EINVAL;
            return {};
        }
        if (text.size() == INT32_MAX) {
            *code = EOVERFLOW;
            *offset = streamOffset(stream);
            return {};
        }
        text.push_back(static_cast<char>(c));
        *offset += 1;
    }
    *status = 0;
    *offset = streamOffset(stream);
    return elite_string_slice(text.data(), static_cast<int32_t>(text.size()));
}

extern "C" int32_t elite_write_text(std::FILE* stream, const char* text, int32_t newline) noexcept {
    auto* out = stream ? stream : stdout;
    if (std::fputs(text, out) == EOF || (newline && std::fputc('\n', out) == EOF)) return -1;
    return stream ? 0 : std::fflush(out);
}

extern "C" const uint8_t* elite_text_data(const char* text) noexcept {
    return reinterpret_cast<const uint8_t*>(text);
}

extern "C" EliteString elite_text_copy(const uint8_t* data, int32_t length) noexcept {
    if (length <= 0 || std::memchr(data, 0, length)) return {};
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

extern "C" EliteString elite_read_chunk(std::FILE* stream, int32_t limit, int32_t* status, int32_t* code,
                                       int64_t* offset) noexcept {
    *status = -1;
    *code = 0;
    *offset = stream ? streamOffset(stream) : 0;
    if (!stream || limit <= 0) {
        *code = EINVAL;
        return {};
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
            return {};
        }
        if (auto* nul = static_cast<char*>(std::memchr(buffer, 0, n))) {
            *code = EINVAL;
            *offset += static_cast<int64_t>(nul - buffer);
            return {};
        }
        text.append(buffer, n);
        *offset += static_cast<int64_t>(n);
        if (n < count) break;
        limit -= static_cast<int32_t>(n);
    }
    *status = text.empty() ? 1 : 0;
    return elite_string_slice(text.data(), static_cast<int32_t>(text.size()));
}

extern "C" int32_t elite_read_into(std::FILE* stream, uint8_t* data, int32_t capacity) noexcept {
    if (!stream || !data || capacity <= 0) return -1;
    auto count = std::fread(data, 1, capacity, stream);
    return std::ferror(stream) ? -1 : static_cast<int32_t>(count);
}

// The bootstrap scalar backend returns bare C pointers, including through
// closures. Keep their addresses stable for one execution of the program.
namespace {
thread_local std::deque<std::string> bootstrapStrings;
}

extern "C" const char* elite_bootstrap_concat(const char* a, const char* b) noexcept {
    return bootstrapStrings.emplace_back(a).append(b).c_str();
}

extern "C" const char* elite_bootstrap_slice(const char* data, int32_t count) noexcept {
    if (count < 0) std::abort();
    return bootstrapStrings.emplace_back(data, static_cast<size_t>(count)).c_str();
}

extern "C" void elite_bootstrap_reset_strings() noexcept {
    bootstrapStrings.clear();
}
