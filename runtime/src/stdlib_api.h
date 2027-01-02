#pragma once
#include <cstdint>
#include <cstdio>

// Native String ABI, 64-bit little endian. Odd tags encode up to 14 bytes
// following the tag. Aligned heap owners have an eight-byte reference header.
// Static data is four-byte aligned and tagged with bit 1.
struct EliteString {
    uintptr_t bits = 1;
    uint64_t length = 0;

    const char* data() const noexcept {
        if (bits & 1) return reinterpret_cast<const char*>(this) + 1;
        if (bits & 2) return reinterpret_cast<const char*>(bits - 2);
        return bits ? reinterpret_cast<const char*>(bits + 8) : "";
    }
};
static_assert(sizeof(EliteString) == 16 && sizeof(uintptr_t) == 8);

// The JIT and the native runtime must agree on the scalar C ABI.
extern "C" {
int64_t elite_arena_epoch() noexcept;
void elite_set_args(int32_t, char**) noexcept;
using EliteEmit = int32_t (*)(void*, const char*);
using EliteRead = int32_t (*)(const char*, void*, EliteEmit);
using EliteFiles = int32_t (*)(const char*, const char*, void*, EliteEmit);
using EliteLocate = const char* (*)(const char*, const char*, const char*, const char*);
using EliteVisit = int32_t (*)(void*, const char*, int32_t);
EliteString elite_compile_project(EliteString, EliteString, EliteRead, EliteFiles, EliteLocate,
                                  void*, EliteVisit) noexcept;
int32_t elite_build_executable(const char*, const char*) noexcept;
int32_t elite_arg_count() noexcept;
const char* elite_arg(int32_t) noexcept;
int32_t elite_write_error(const char*, int32_t) noexcept;
EliteString elite_read_chunk(std::FILE*, int32_t, int32_t*) noexcept;
int32_t elite_read_into(std::FILE*, uint8_t*, int32_t) noexcept;
void elite_string_retain(uintptr_t) noexcept;
void elite_string_release(uintptr_t) noexcept;
const char* elite_string_export(const char*) noexcept;
void elite_string_free(const char*) noexcept;
EliteString elite_string_slice(const char*, int32_t) noexcept;
EliteString elite_compile_project_impl(const char*, const char*, EliteRead, EliteFiles, EliteLocate,
                                       void*, EliteVisit, decltype(&elite_string_slice),
                                       decltype(&elite_string_free)) noexcept;
EliteString elite_string_concat(const char*, int32_t, const char*, int32_t) noexcept;
EliteString elite_format_int(int32_t) noexcept;
EliteString elite_read_text(std::FILE*, int32_t, int32_t*) noexcept;
int32_t elite_write_text(std::FILE*, const char*, int32_t) noexcept;
const uint8_t* elite_text_data(const char*) noexcept;
EliteString elite_text_copy(const uint8_t*, int32_t) noexcept;
EliteString elite_fs_path(int32_t, EliteString, EliteString, int32_t*) noexcept;
int32_t elite_fs_kind(const char*, int32_t, int32_t*) noexcept;
int64_t elite_fs_size(const char*, int32_t*) noexcept;
void* elite_fs_list(const char*, int32_t*, int32_t*) noexcept;
EliteString elite_fs_entry(void*, int32_t) noexcept;
void elite_fs_release(void*) noexcept;
int32_t elite_fs_change(int32_t, const char*, const char*) noexcept;
}
