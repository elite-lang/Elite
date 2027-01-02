#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE
#endif
#include "stdlib_api.h"
#include <cerrno>
#include <cstdint>
#include <cstdio>

namespace {
int32_t hostCode() {
    return errno ? errno : EIO;
}

std::FILE* asFile(void* stream) {
    return static_cast<std::FILE*>(stream);
}
}

extern "C" int32_t elite_errno() noexcept { return errno; }
extern "C" int32_t elite_io_einval() noexcept { return EINVAL; }
extern "C" int32_t elite_io_eio() noexcept { return EIO; }
extern "C" int32_t elite_io_enomem() noexcept { return ENOMEM; }

extern "C" void* elite_io_open(const char* path, const char* mode, int32_t* code) noexcept {
    *code = 0;
    errno = 0;
    auto* file = std::fopen(path, mode);
    if (!file) *code = hostCode();
    return file;
}

extern "C" int32_t elite_io_close(void* stream, int32_t* code) noexcept {
    *code = 0;
    if (!stream) {
        *code = EINVAL;
        return -1;
    }
    errno = 0;
    if (std::fclose(asFile(stream)) != 0) {
        *code = hostCode();
        return -1;
    }
    return 0;
}

extern "C" int32_t elite_io_read(void* stream, uint8_t* data, int32_t count, int32_t* code) noexcept {
    *code = 0;
    if (!stream || count < 0 || (count > 0 && !data)) {
        *code = EINVAL;
        return -1;
    }
    if (count == 0) return 0;
    errno = 0;
    auto n = std::fread(data, 1, static_cast<size_t>(count), asFile(stream));
    if (n == 0 && std::ferror(asFile(stream))) {
        *code = hostCode();
        return -1;
    }
    return static_cast<int32_t>(n);
}

extern "C" int32_t elite_io_write(void* stream, const uint8_t* data, int32_t count, int32_t* code) noexcept {
    *code = 0;
    if (!stream || count < 0 || (count > 0 && !data)) {
        *code = EINVAL;
        return -1;
    }
    if (count == 0) return 0;
    errno = 0;
    auto n = std::fwrite(data, 1, static_cast<size_t>(count), asFile(stream));
    if (n != static_cast<size_t>(count) || std::ferror(asFile(stream))) {
        *code = hostCode();
        return -1;
    }
    return static_cast<int32_t>(n);
}

extern "C" int64_t elite_io_tell(void* stream, int32_t* code) noexcept {
    *code = 0;
    if (!stream) {
        *code = EINVAL;
        return -1;
    }
    errno = 0;
#ifdef _WIN32
    auto pos = _ftelli64(asFile(stream));
#else
    auto pos = ftello(asFile(stream));
#endif
    if (pos < 0) {
        *code = hostCode();
        return -1;
    }
    return static_cast<int64_t>(pos);
}

extern "C" int32_t elite_io_seek(void* stream, int64_t offset, int32_t origin, int32_t* code) noexcept {
    *code = 0;
    if (!stream || origin < 0 || origin > 2) {
        *code = EINVAL;
        return -1;
    }
    errno = 0;
#ifdef _WIN32
    if (_fseeki64(asFile(stream), offset, origin) != 0) {
#else
    if (fseeko(asFile(stream), static_cast<off_t>(offset), origin) != 0) {
#endif
        *code = hostCode();
        return -1;
    }
    return 0;
}

extern "C" int32_t elite_io_flush(void* stream, int32_t* code) noexcept {
    *code = 0;
    if (!stream) {
        *code = EINVAL;
        return -1;
    }
    errno = 0;
    if (std::fflush(asFile(stream)) != 0) {
        *code = hostCode();
        return -1;
    }
    return 0;
}
