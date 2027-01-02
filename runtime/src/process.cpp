#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "stdlib_api.h"
#include <cerrno>
#include <climits>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <map>
#include <optional>
#include <string>
#include <vector>

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#else
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>
extern char** environ;
#endif

namespace {
struct Command {
    std::string program;
    std::vector<std::string> args;
    std::string cwd;
    std::map<std::string, std::optional<std::string>> env;
    std::vector<uint8_t> input;
    bool hasInput = false;
    std::vector<uint8_t> out;
    std::vector<uint8_t> err;
};

const uint8_t* bytesOf(const std::vector<uint8_t>& data) {
    static const uint8_t empty = 0;
    return data.empty() ? &empty : data.data();
}

bool validEnvName(const char* name) {
    return name && *name && !std::strchr(name, '=');
}

#ifndef _WIN32
int waitStatus(pid_t pid, int32_t* status) {
    int raw = 0;
    while (waitpid(pid, &raw, 0) < 0) {
        if (errno != EINTR) return errno;
    }
    if (WIFEXITED(raw)) {
        *status = WEXITSTATUS(raw);
        return 0;
    }
    if (WIFSIGNALED(raw)) {
        *status = 128 + WTERMSIG(raw);
        return 0;
    }
    return EINVAL;
}

int appendRead(int fd, std::vector<uint8_t>& dest) {
    uint8_t buf[4096];
    while (true) {
        ssize_t n = ::read(fd, buf, sizeof buf);
        if (n > 0) {
            if (dest.size() + static_cast<size_t>(n) > static_cast<size_t>(INT32_MAX)) return EOVERFLOW;
            dest.insert(dest.end(), buf, buf + n);
            return 0;
        }
        if (n == 0) return 1;
        if (errno == EINTR) continue;
        return errno;
    }
}

struct EnvBlock {
    std::vector<std::string> storage;
    std::vector<char*> ptrs;
};

EnvBlock buildEnv(const Command& command) {
    EnvBlock block;
    std::map<std::string, std::string> values;
    for (char** item = environ; item && *item; ++item) {
        std::string entry = *item;
        auto eq = entry.find('=');
        if (eq == std::string::npos) continue;
        values[entry.substr(0, eq)] = entry.substr(eq + 1);
    }
    for (const auto& [name, value] : command.env) {
        if (value) values[name] = *value;
        else values.erase(name);
    }
    for (auto& [name, value] : values) block.storage.push_back(name + "=" + value);
    for (auto& entry : block.storage) block.ptrs.push_back(entry.data());
    block.ptrs.push_back(nullptr);
    return block;
}

int setNonblock(int fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags < 0) return errno;
    if (fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) return errno;
    return 0;
}

int spawnPosix(Command* command, bool capture, int* inWrite, int* outRead, int* errRead, pid_t* pid) {
    int inp[2] = {-1, -1};
    int outp[2] = {-1, -1};
    int errp[2] = {-1, -1};
    auto closePipe = [](int* ends) {
        if (ends[0] >= 0) close(ends[0]);
        if (ends[1] >= 0) close(ends[1]);
        ends[0] = ends[1] = -1;
    };
    if (command->hasInput && pipe(inp)) return errno;
    if (capture && (pipe(outp) || pipe(errp))) {
        int error = errno;
        closePipe(inp);
        closePipe(outp);
        closePipe(errp);
        return error;
    }
    posix_spawn_file_actions_t actions;
    if (posix_spawn_file_actions_init(&actions)) {
        int error = errno ? errno : EINVAL;
        closePipe(inp);
        closePipe(outp);
        closePipe(errp);
        return error;
    }
    int error = 0;
    if (!command->cwd.empty()) error = posix_spawn_file_actions_addchdir_np(&actions, command->cwd.c_str());
    if (!error && command->hasInput) {
        error = posix_spawn_file_actions_adddup2(&actions, inp[0], STDIN_FILENO);
        if (!error) error = posix_spawn_file_actions_addclose(&actions, inp[0]);
        if (!error) error = posix_spawn_file_actions_addclose(&actions, inp[1]);
    }
    if (!error && capture) {
        error = posix_spawn_file_actions_adddup2(&actions, outp[1], STDOUT_FILENO);
        if (!error) error = posix_spawn_file_actions_adddup2(&actions, errp[1], STDERR_FILENO);
        if (!error) error = posix_spawn_file_actions_addclose(&actions, outp[0]);
        if (!error) error = posix_spawn_file_actions_addclose(&actions, errp[0]);
        if (!error) error = posix_spawn_file_actions_addclose(&actions, outp[1]);
        if (!error) error = posix_spawn_file_actions_addclose(&actions, errp[1]);
    }
    if (error) {
        posix_spawn_file_actions_destroy(&actions);
        closePipe(inp);
        closePipe(outp);
        closePipe(errp);
        return error;
    }
    std::vector<char*> argv;
    argv.push_back(command->program.data());
    for (auto& arg : command->args) argv.push_back(arg.data());
    argv.push_back(nullptr);
    auto env = buildEnv(*command);
    error = posix_spawnp(pid, command->program.c_str(), &actions, nullptr, argv.data(), env.ptrs.data());
    posix_spawn_file_actions_destroy(&actions);
    if (inp[0] >= 0) close(inp[0]);
    if (outp[1] >= 0) close(outp[1]);
    if (errp[1] >= 0) close(errp[1]);
    inp[0] = outp[1] = errp[1] = -1;
    if (error) {
        closePipe(inp);
        closePipe(outp);
        closePipe(errp);
        return error;
    }
    *inWrite = inp[1];
    *outRead = outp[0];
    *errRead = errp[0];
    inp[1] = outp[0] = errp[0] = -1;
    return 0;
}

int writeInput(int fd, const std::vector<uint8_t>& input, size_t& offset) {
    while (offset < input.size()) {
        ssize_t n = ::write(fd, input.data() + offset, input.size() - offset);
        if (n > 0) {
            offset += static_cast<size_t>(n);
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return 0;
        if (n < 0 && errno == EPIPE) {
            offset = input.size();
            return 0;
        }
        return errno ? errno : EIO;
    }
    return 0;
}

int runPosix(Command* command, int32_t* status) {
    int inWrite = -1, outRead = -1, errRead = -1;
    pid_t pid = 0;
    int error = spawnPosix(command, false, &inWrite, &outRead, &errRead, &pid);
    if (error) return error;
    if (inWrite >= 0) {
        size_t offset = 0;
        error = writeInput(inWrite, command->input, offset);
        close(inWrite);
        if (error) {
            kill(pid, SIGKILL);
            waitStatus(pid, status);
            return error;
        }
    }
    return waitStatus(pid, status);
}

int capturePosix(Command* command, int32_t* status) {
    int inWrite = -1, outRead = -1, errRead = -1;
    pid_t pid = 0;
    int error = spawnPosix(command, true, &inWrite, &outRead, &errRead, &pid);
    if (error) return error;
    if (inWrite >= 0) {
        error = setNonblock(inWrite);
        if (error) {
            close(inWrite);
            close(outRead);
            close(errRead);
            kill(pid, SIGKILL);
            waitStatus(pid, status);
            return error;
        }
    }
    size_t written = 0;
    bool inOpen = inWrite >= 0;
    bool outOpen = true;
    bool errOpen = true;
    if (inOpen && written >= command->input.size()) {
        close(inWrite);
        inWrite = -1;
        inOpen = false;
    }
    while (inOpen || outOpen || errOpen) {
        pollfd fds[3];
        int count = 0;
        int inIndex = -1, outIndex = -1, errIndex = -1;
        if (inOpen) {
            fds[count] = {inWrite, POLLOUT, 0};
            inIndex = count++;
        }
        if (outOpen) {
            fds[count] = {outRead, POLLIN, 0};
            outIndex = count++;
        }
        if (errOpen) {
            fds[count] = {errRead, POLLIN, 0};
            errIndex = count++;
        }
        int ready = poll(fds, count, -1);
        if (ready < 0) {
            if (errno == EINTR) continue;
            error = errno;
            break;
        }
        if (inOpen && (fds[inIndex].revents & (POLLOUT | POLLERR | POLLHUP))) {
            int wrote = writeInput(inWrite, command->input, written);
            if (wrote) {
                error = wrote;
                break;
            }
            if (written >= command->input.size()) {
                close(inWrite);
                inWrite = -1;
                inOpen = false;
            }
        }
        if (outOpen && (fds[outIndex].revents & (POLLIN | POLLHUP | POLLERR))) {
            int got = appendRead(outRead, command->out);
            if (got == 1) outOpen = false;
            else if (got) {
                error = got;
                break;
            }
        }
        if (errOpen && (fds[errIndex].revents & (POLLIN | POLLHUP | POLLERR))) {
            int got = appendRead(errRead, command->err);
            if (got == 1) errOpen = false;
            else if (got) {
                error = got;
                break;
            }
        }
    }
    if (inWrite >= 0) close(inWrite);
    if (outRead >= 0) close(outRead);
    if (errRead >= 0) close(errRead);
    if (error) {
        kill(pid, SIGKILL);
        waitStatus(pid, status);
        return error;
    }
    return waitStatus(pid, status);
}
#else
std::string quoteArg(const std::string& arg) {
    if (!arg.empty() && arg.find_first_of(" \t\"") == std::string::npos) return arg;
    std::string quoted = "\"";
    size_t slashes = 0;
    for (char ch : arg) {
        if (ch == '\\') {
            ++slashes;
            continue;
        }
        if (ch == '"') quoted.append(slashes * 2 + 1, '\\');
        else quoted.append(slashes, '\\');
        slashes = 0;
        quoted.push_back(ch);
    }
    quoted.append(slashes * 2, '\\');
    quoted.push_back('"');
    return quoted;
}

std::string windowsEnv(const Command& command) {
    std::map<std::string, std::string> values;
    if (char* block = GetEnvironmentStringsA()) {
        for (char* item = block; *item; item += std::strlen(item) + 1) {
            std::string entry = item;
            auto eq = entry.find('=');
            if (eq == std::string::npos || eq == 0) continue;
            values[entry.substr(0, eq)] = entry.substr(eq + 1);
        }
        FreeEnvironmentStringsA(block);
    }
    for (const auto& [name, value] : command.env) {
        if (value) values[name] = *value;
        else values.erase(name);
    }
    std::string packed;
    for (const auto& [name, value] : values) {
        packed += name;
        packed.push_back('=');
        packed += value;
        packed.push_back('\0');
    }
    packed.push_back('\0');
    return packed;
}

int spawnWindows(Command* command, bool capture, HANDLE* inWrite, HANDLE* outRead, HANDLE* errRead,
                 PROCESS_INFORMATION* info) {
    SECURITY_ATTRIBUTES inherit{sizeof(SECURITY_ATTRIBUTES), nullptr, TRUE};
    HANDLE inRead = nullptr, outWrite = nullptr, errWrite = nullptr;
    auto closeHandle = [](HANDLE& handle) {
        if (handle) {
            CloseHandle(handle);
            handle = nullptr;
        }
    };
    if (command->hasInput && !CreatePipe(&inRead, inWrite, &inherit, 0))
        return GetLastError() ? static_cast<int>(GetLastError()) : EINVAL;
    if (command->hasInput) SetHandleInformation(*inWrite, HANDLE_FLAG_INHERIT, 0);
    if (capture && (!CreatePipe(outRead, &outWrite, &inherit, 0) || !CreatePipe(errRead, &errWrite, &inherit, 0))) {
        int error = GetLastError() ? static_cast<int>(GetLastError()) : EINVAL;
        closeHandle(inRead);
        closeHandle(*inWrite);
        closeHandle(*outRead);
        closeHandle(outWrite);
        closeHandle(*errRead);
        closeHandle(errWrite);
        return error;
    }
    if (capture) {
        SetHandleInformation(*outRead, HANDLE_FLAG_INHERIT, 0);
        SetHandleInformation(*errRead, HANDLE_FLAG_INHERIT, 0);
    }
    std::string line = quoteArg(command->program);
    for (const auto& arg : command->args) {
        line.push_back(' ');
        line += quoteArg(arg);
    }
    STARTUPINFOA start{};
    start.cb = sizeof(start);
    start.dwFlags = STARTF_USESTDHANDLES;
    start.hStdInput = command->hasInput ? inRead : GetStdHandle(STD_INPUT_HANDLE);
    start.hStdOutput = capture ? outWrite : GetStdHandle(STD_OUTPUT_HANDLE);
    start.hStdError = capture ? errWrite : GetStdHandle(STD_ERROR_HANDLE);
    std::vector<char> mutableLine(line.begin(), line.end());
    mutableLine.push_back(0);
    auto env = windowsEnv(*command);
    const char* cwd = command->cwd.empty() ? nullptr : command->cwd.c_str();
    BOOL started = CreateProcessA(nullptr, mutableLine.data(), nullptr, nullptr, TRUE, 0,
                                  env.data(), cwd, &start, info);
    closeHandle(inRead);
    closeHandle(outWrite);
    closeHandle(errWrite);
    if (!started) {
        int error = GetLastError() ? static_cast<int>(GetLastError()) : EINVAL;
        closeHandle(*inWrite);
        closeHandle(*outRead);
        closeHandle(*errRead);
        return error;
    }
    return 0;
}

int writeWindows(HANDLE handle, const std::vector<uint8_t>& input) {
    size_t offset = 0;
    while (offset < input.size()) {
        DWORD n = 0;
        DWORD want = static_cast<DWORD>(std::min(input.size() - offset, size_t{4096}));
        if (!WriteFile(handle, input.data() + offset, want, &n, nullptr)) {
            DWORD error = GetLastError();
            if (error == ERROR_BROKEN_PIPE || error == ERROR_NO_DATA) return 0;
            return error ? static_cast<int>(error) : EIO;
        }
        if (n == 0) return EIO;
        offset += n;
    }
    return 0;
}

int runWindows(Command* command, int32_t* status) {
    HANDLE inWrite = nullptr, outRead = nullptr, errRead = nullptr;
    PROCESS_INFORMATION info{};
    int error = spawnWindows(command, false, &inWrite, &outRead, &errRead, &info);
    if (error) return error;
    if (inWrite) {
        error = writeWindows(inWrite, command->input);
        CloseHandle(inWrite);
    }
    WaitForSingleObject(info.hProcess, INFINITE);
    DWORD code = 0;
    GetExitCodeProcess(info.hProcess, &code);
    *status = static_cast<int32_t>(code);
    CloseHandle(info.hThread);
    CloseHandle(info.hProcess);
    return error;
}

int captureWindows(Command* command, int32_t* status) {
    HANDLE inWrite = nullptr, outRead = nullptr, errRead = nullptr;
    PROCESS_INFORMATION info{};
    int error = spawnWindows(command, true, &inWrite, &outRead, &errRead, &info);
    if (error) return error;
    auto closeHandle = [](HANDLE& handle) {
        if (handle) {
            CloseHandle(handle);
            handle = nullptr;
        }
    };
    auto drain = [](HANDLE handle, std::vector<uint8_t>& dest) -> int {
        uint8_t buf[4096];
        while (true) {
            DWORD n = 0;
            if (!ReadFile(handle, buf, sizeof buf, &n, nullptr)) {
                DWORD error = GetLastError();
                if (error == ERROR_BROKEN_PIPE) return 0;
                return error ? static_cast<int>(error) : EIO;
            }
            if (n == 0) return 0;
            if (dest.size() + n > static_cast<size_t>(INT32_MAX)) return EOVERFLOW;
            dest.insert(dest.end(), buf, buf + n);
        }
    };
    size_t written = 0;
    bool inOpen = inWrite != nullptr;
    HANDLE readers[2] = {outRead, errRead};
    std::vector<uint8_t>* dests[2] = {&command->out, &command->err};
    bool open[2] = {true, true};
    while (inOpen || open[0] || open[1]) {
        bool progressed = false;
        if (inOpen) {
            DWORD n = 0;
            DWORD want = static_cast<DWORD>(std::min(command->input.size() - written, size_t{4096}));
            if (written >= command->input.size() ||
                !WriteFile(inWrite, command->input.data() + written, want, &n, nullptr) || n == 0) {
                closeHandle(inWrite);
                inOpen = false;
                progressed = true;
            } else {
                written += n;
                progressed = true;
            }
        }
        for (int i = 0; i < 2; ++i) {
            if (!open[i]) continue;
            DWORD available = 0;
            if (!PeekNamedPipe(readers[i], nullptr, 0, nullptr, &available, nullptr)) {
                DWORD peek = GetLastError();
                if (peek == ERROR_BROKEN_PIPE) {
                    open[i] = false;
                    progressed = true;
                    continue;
                }
                error = peek ? static_cast<int>(peek) : EIO;
                break;
            }
            if (available == 0) continue;
            uint8_t buf[4096];
            DWORD n = 0;
            DWORD want = available < sizeof buf ? available : sizeof buf;
            if (!ReadFile(readers[i], buf, want, &n, nullptr)) {
                DWORD readError = GetLastError();
                if (readError == ERROR_BROKEN_PIPE) {
                    open[i] = false;
                    progressed = true;
                    continue;
                }
                error = readError ? static_cast<int>(readError) : EIO;
                break;
            }
            if (n == 0) open[i] = false;
            else {
                if (dests[i]->size() + n > static_cast<size_t>(INT32_MAX)) {
                    error = EOVERFLOW;
                    break;
                }
                dests[i]->insert(dests[i]->end(), buf, buf + n);
            }
            progressed = true;
        }
        if (error) break;
        if (!progressed) {
            DWORD wait = WaitForSingleObject(info.hProcess, 10);
            if (wait == WAIT_OBJECT_0) {
                if (inOpen) closeHandle(inWrite);
                inOpen = false;
                for (int i = 0; i < 2; ++i) {
                    if (!open[i]) continue;
                    int got = drain(readers[i], *dests[i]);
                    if (got) error = got;
                    open[i] = false;
                }
                break;
            }
        }
    }
    if (error) TerminateProcess(info.hProcess, 1);
    WaitForSingleObject(info.hProcess, INFINITE);
    DWORD code = 0;
    GetExitCodeProcess(info.hProcess, &code);
    *status = static_cast<int32_t>(code);
    CloseHandle(info.hThread);
    CloseHandle(info.hProcess);
    closeHandle(inWrite);
    closeHandle(outRead);
    closeHandle(errRead);
    return error;
}
#endif
}

extern "C" EliteString elite_get_env(EliteString input, int32_t* found) noexcept {
    auto name = input.data();
    *found = 0;
    if (!name || !*name) return {};
    const char* value = std::getenv(name);
    if (!value) return {};
    *found = 1;
    return elite_string_slice(value, static_cast<int32_t>(std::strlen(value)));
}

extern "C" void* elite_command_create(const char* program) noexcept {
    try {
        auto* command = new Command;
        if (program) command->program = program;
        return command;
    } catch (...) {
        return nullptr;
    }
}

extern "C" int32_t elite_command_arg(void* handle, const char* arg) noexcept {
    auto* command = static_cast<Command*>(handle);
    if (!command || !arg) return EINVAL;
    try {
        command->args.emplace_back(arg);
        return 0;
    } catch (...) {
        return ENOMEM;
    }
}

extern "C" int32_t elite_command_cwd(void* handle, const char* path) noexcept {
    auto* command = static_cast<Command*>(handle);
    if (!command || !path) return EINVAL;
    try {
        command->cwd = path;
        return 0;
    } catch (...) {
        return ENOMEM;
    }
}

extern "C" int32_t elite_command_env(void* handle, const char* name, const char* value) noexcept {
    auto* command = static_cast<Command*>(handle);
    if (!command || !validEnvName(name) || !value) return EINVAL;
    try {
        command->env[name] = value;
        return 0;
    } catch (...) {
        return ENOMEM;
    }
}

extern "C" int32_t elite_command_unset_env(void* handle, const char* name) noexcept {
    auto* command = static_cast<Command*>(handle);
    if (!command || !validEnvName(name)) return EINVAL;
    try {
        command->env[name] = std::nullopt;
        return 0;
    } catch (...) {
        return ENOMEM;
    }
}

extern "C" int32_t elite_command_input(void* handle, const uint8_t* data, int32_t size) noexcept {
    auto* command = static_cast<Command*>(handle);
    if (!command || size < 0 || (size > 0 && !data)) return EINVAL;
    try {
        command->input.assign(data, data + size);
        command->hasInput = true;
        return 0;
    } catch (...) {
        return ENOMEM;
    }
}

extern "C" int32_t elite_command_run(void* handle, int32_t* status) noexcept {
    *status = 0;
    auto* command = static_cast<Command*>(handle);
    if (!command || command->program.empty()) return EINVAL;
    try {
#ifdef _WIN32
        return runWindows(command, status);
#else
        return runPosix(command, status);
#endif
    } catch (const std::bad_alloc&) {
        return ENOMEM;
    } catch (...) {
        return EINVAL;
    }
}

extern "C" int32_t elite_command_capture(void* handle, int32_t* status) noexcept {
    *status = 0;
    auto* command = static_cast<Command*>(handle);
    if (!command || command->program.empty()) return EINVAL;
    try {
        command->out.clear();
        command->err.clear();
#ifdef _WIN32
        return captureWindows(command, status);
#else
        return capturePosix(command, status);
#endif
    } catch (const std::bad_alloc&) {
        return ENOMEM;
    } catch (...) {
        return EINVAL;
    }
}

extern "C" const uint8_t* elite_command_stdout(void* handle) noexcept {
    auto* command = static_cast<Command*>(handle);
    if (!command) {
        static const uint8_t empty = 0;
        return &empty;
    }
    return bytesOf(command->out);
}

extern "C" int32_t elite_command_stdout_size(void* handle) noexcept {
    auto* command = static_cast<Command*>(handle);
    if (!command || command->out.size() > static_cast<size_t>(INT32_MAX)) return 0;
    return static_cast<int32_t>(command->out.size());
}

extern "C" const uint8_t* elite_command_stderr(void* handle) noexcept {
    auto* command = static_cast<Command*>(handle);
    if (!command) {
        static const uint8_t empty = 0;
        return &empty;
    }
    return bytesOf(command->err);
}

extern "C" int32_t elite_command_stderr_size(void* handle) noexcept {
    auto* command = static_cast<Command*>(handle);
    if (!command || command->err.size() > static_cast<size_t>(INT32_MAX)) return 0;
    return static_cast<int32_t>(command->err.size());
}

extern "C" void elite_command_release(void* handle) noexcept {
    delete static_cast<Command*>(handle);
}
