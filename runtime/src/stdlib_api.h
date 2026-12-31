#pragma once
#include <cstdint>
#include <cstdio>

// The JIT and the native runtime must agree on the scalar C ABI.
extern "C" {
int64_t elite_arena_epoch() noexcept;
void elite_set_args(int32_t, char**) noexcept;
int32_t elite_arg_count() noexcept;
const char* elite_arg(int32_t) noexcept;
int32_t elite_write_error(const char*, int32_t) noexcept;
const char* elite_read_chunk(std::FILE*, int32_t, int32_t*) noexcept;
const char* elite_string_slice(const char*, int32_t) noexcept;
const char* elite_string_concat(const char*, const char*) noexcept;
const char* elite_format_int(int32_t) noexcept;
const char* elite_read_text(std::FILE*, int32_t, int32_t*) noexcept;
int32_t elite_write_text(std::FILE*, const char*, int32_t) noexcept;
const uint8_t* elite_text_data(const char*) noexcept;
const char* elite_text_copy(const uint8_t*, int32_t) noexcept;
const char* elite_fs_path(int32_t, const char*, const char*, int32_t*) noexcept;
int32_t elite_fs_kind(const char*, int32_t, int32_t*) noexcept;
int64_t elite_fs_size(const char*, int32_t*) noexcept;
void* elite_fs_list(const char*, int32_t*, int32_t*) noexcept;
const char* elite_fs_entry(void*, int32_t) noexcept;
void elite_fs_release(void*) noexcept;
int32_t elite_fs_change(int32_t, const char*, const char*) noexcept;
}
