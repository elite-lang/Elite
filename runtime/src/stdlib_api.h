#pragma once
#include <cstdint>
#include <cstdio>

// The JIT and the native runtime must agree on the scalar C ABI.
extern "C" {
void* elite_thread_start(void (*)(void*), void*) noexcept;
void elite_thread_join(void*) noexcept;
int64_t elite_arena_epoch() noexcept;
void elite_set_args(int32_t, char**) noexcept;
using EliteEmit = int32_t (*)(void*, const char*);
using EliteRead = int32_t (*)(const char*, void*, EliteEmit);
using EliteFiles = int32_t (*)(const char*, const char*, void*, EliteEmit);
using EliteLocate = const char* (*)(const char*, const char*, const char*, const char*);
using EliteVisit = int32_t (*)(void*, const char*, int32_t);
const char* elite_compile_project(const char*, const char*, EliteRead, EliteFiles, EliteLocate,
                                  void*, EliteVisit) noexcept;
int32_t elite_build_executable(const char*, const char*) noexcept;
int32_t elite_build_executable_opt(const char*, const char*, int32_t) noexcept;
int32_t elite_emit_object(const char*, const char*, int32_t) noexcept;
int32_t elite_link_executable(const char*, const char*) noexcept;
int32_t elite_arg_count() noexcept;
const char* elite_arg(int32_t) noexcept;
int32_t elite_write_error(const char*, int32_t) noexcept;
const char* elite_read_chunk(std::FILE*, int32_t, int32_t*, int32_t*, int64_t*) noexcept;
const char* elite_string_slice(const char*, int32_t) noexcept;
const char* elite_string_concat(const char*, const char*) noexcept;
const char* elite_owned_text(const char*) noexcept;
const char* elite_format_int(int32_t) noexcept;
const char* elite_read_text(std::FILE*, int32_t, int32_t*, int32_t*, int64_t*) noexcept;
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
const char* elite_text_copy(const uint8_t*, int32_t) noexcept;
const char* elite_fs_path(int32_t, const char*, const char*, int32_t*) noexcept;
int32_t elite_fs_kind(const char*, int32_t, int32_t*) noexcept;
int64_t elite_fs_size(const char*, int32_t*) noexcept;
void* elite_fs_list(const char*, int32_t*, int32_t*) noexcept;
const char* elite_fs_entry(void*, int32_t) noexcept;
void elite_fs_release(void*) noexcept;
int32_t elite_fs_change(int32_t, const char*, const char*) noexcept;
void* elite_fs_walk(const char*, int32_t*, int32_t*) noexcept;
const char* elite_fs_temp_dir(int32_t*) noexcept;
const char* elite_fs_temp_create(const char*, int32_t*) noexcept;
int64_t elite_fs_mtime(const char*, int32_t*) noexcept;
const char* elite_get_env(const char*, int32_t*) noexcept;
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
const char* elite_format_float(double) noexcept;
int64_t elite_unix_seconds() noexcept;
int64_t elite_unix_millis() noexcept;
int64_t elite_monotonic_millis() noexcept;
}
