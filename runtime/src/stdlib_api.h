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
void* elite_thread_start(void (*)(void*), void*) noexcept;
void elite_thread_join(void*) noexcept;
void elite_thread_sleep(int64_t) noexcept;
void elite_sync_fail(const char*) noexcept;
int32_t elite_sync_held() noexcept;
void* elite_mutex_create(int32_t) noexcept;
void elite_mutex_retain(void*) noexcept;
void elite_mutex_release(void*) noexcept;
void elite_mutex_lock(void*) noexcept;
int32_t elite_mutex_trylock(void*) noexcept;
void elite_mutex_unlock(void*) noexcept;
int32_t elite_mutex_get(void*) noexcept;
void elite_mutex_set(void*, int32_t) noexcept;
void* elite_atomic_create(int32_t) noexcept;
void elite_atomic_retain(void*) noexcept;
void elite_atomic_release(void*) noexcept;
int32_t elite_atomic_load(void*) noexcept;
void elite_atomic_store(void*, int32_t) noexcept;
int32_t elite_atomic_fetch_add(void*, int32_t) noexcept;
void* elite_cond_create() noexcept;
void elite_cond_retain(void*) noexcept;
void elite_cond_release(void*) noexcept;
void elite_cond_wait(void*, void*) noexcept;
void elite_cond_notify(void*) noexcept;
void elite_cond_notify_all(void*) noexcept;
void* elite_channel_create(int32_t) noexcept;
void elite_channel_retain(void*) noexcept;
void elite_channel_release(void*) noexcept;
int32_t elite_channel_send(void*, int32_t) noexcept;
int32_t elite_channel_recv(void*, int32_t*) noexcept;
void elite_channel_close(void*) noexcept;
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
int32_t elite_build_executable_opt(const char*, const char*, int32_t) noexcept;
int32_t elite_emit_object(const char*, const char*, int32_t) noexcept;
int32_t elite_link_executable(const char*, const char*) noexcept;
int32_t elite_arg_count() noexcept;
const char* elite_arg(int32_t) noexcept;
int32_t elite_write_error(const char*, int32_t) noexcept;
EliteString elite_read_chunk(std::FILE*, int32_t, int32_t*, int32_t*, int64_t*) noexcept;
int32_t elite_read_into(std::FILE*, uint8_t*, int32_t) noexcept;
const char* elite_bootstrap_concat(const char*, const char*) noexcept;
const char* elite_bootstrap_slice(const char*, int32_t) noexcept;
void elite_bootstrap_reset_strings() noexcept;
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
EliteString elite_read_text(std::FILE*, int32_t, int32_t*, int32_t*, int64_t*) noexcept;
int32_t elite_write_text(std::FILE*, const char*, int32_t) noexcept;
int32_t elite_errno() noexcept;
int32_t elite_io_einval() noexcept;
int32_t elite_io_eio() noexcept;
int32_t elite_io_enomem() noexcept;
void* elite_io_open(const char*, const char*, int32_t*) noexcept;
int32_t elite_io_close(void*, int32_t*) noexcept;
int32_t elite_io_read(void*, uint8_t*, int32_t, int32_t*) noexcept;
int32_t elite_io_write(void*, const uint8_t*, int32_t, int32_t*) noexcept;
int64_t elite_io_tell(void*, int32_t*) noexcept;
int32_t elite_io_seek(void*, int64_t, int32_t, int32_t*) noexcept;
int32_t elite_io_flush(void*, int32_t*) noexcept;
const uint8_t* elite_text_data(const char*) noexcept;
EliteString elite_text_copy(const uint8_t*, int32_t) noexcept;
EliteString elite_fs_path(int32_t, EliteString, EliteString, int32_t*) noexcept;
int32_t elite_fs_kind(const char*, int32_t, int32_t*) noexcept;
int64_t elite_fs_size(const char*, int32_t*) noexcept;
void* elite_fs_list(const char*, int32_t*, int32_t*) noexcept;
EliteString elite_fs_entry(void*, int32_t) noexcept;
void elite_fs_release(void*) noexcept;
int32_t elite_fs_change(int32_t, const char*, const char*) noexcept;
void* elite_fs_walk(const char*, int32_t*, int32_t*) noexcept;
EliteString elite_fs_temp_dir(int32_t*) noexcept;
EliteString elite_fs_temp_create(EliteString, int32_t*) noexcept;
int64_t elite_fs_mtime(const char*, int32_t*) noexcept;
EliteString elite_get_env(EliteString, int32_t*) noexcept;
void* elite_command_create(const char*) noexcept;
int32_t elite_command_arg(void*, const char*) noexcept;
int32_t elite_command_cwd(void*, const char*) noexcept;
int32_t elite_command_env(void*, const char*, const char*) noexcept;
int32_t elite_command_unset_env(void*, const char*) noexcept;
int32_t elite_command_input(void*, const uint8_t*, int32_t) noexcept;
int32_t elite_command_run(void*, int32_t*) noexcept;
int32_t elite_command_capture(void*, int32_t*) noexcept;
const uint8_t* elite_command_stdout(void*) noexcept;
int32_t elite_command_stdout_size(void*) noexcept;
const uint8_t* elite_command_stderr(void*) noexcept;
int32_t elite_command_stderr_size(void*) noexcept;
void elite_command_release(void*) noexcept;
int32_t elite_parse_float(const char*, double*) noexcept;
int32_t elite_float_class(double) noexcept;
EliteString elite_format_float(double) noexcept;
int64_t elite_unix_seconds() noexcept;
int64_t elite_unix_millis() noexcept;
int64_t elite_monotonic_millis() noexcept;
}
