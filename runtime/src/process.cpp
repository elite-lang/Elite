#include "stdlib_api.h"
#include <cerrno>
#include <climits>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#ifdef _WIN32
#include <process.h>
#include <windows.h>
#else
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
    std::vector<uint8_t> out;
    std::vector<uint8_t> err;
};

const uint8_t* bytesOf(const std::vector<uint8_t>& data) {
    static const uint8_t empty = 0;
    return data.empty() ? &empty : data.data();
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

int capturePosix(Command* command, int32_t* status) {
    int outp[2] = {-1, -1};
    int errp[2] = {-1, -1};
    auto closePipe = [](int* ends) {
        if (ends[0] >= 0) close(ends[0]);
        if (ends[1] >= 0) close(ends[1]);
        ends[0] = ends[1] = -1;
    };
    if (pipe(outp) || pipe(errp)) {
        int error = errno;
        closePipe(outp);
        closePipe(errp);
        return error;
    }
    posix_spawn_file_actions_t actions;
    if (posix_spawn_file_actions_init(&actions)) {
        int error = errno ? errno : EINVAL;
        closePipe(outp);
        closePipe(errp);
        return error;
    }
    int error = posix_spawn_file_actions_adddup2(&actions, outp[1], STDOUT_FILENO);
    if (!error) error = posix_spawn_file_actions_adddup2(&actions, errp[1], STDERR_FILENO);
    if (!error) error = posix_spawn_file_actions_addclose(&actions, outp[0]);
    if (!error) error = posix_spawn_file_actions_addclose(&actions, errp[0]);
    if (!error) error = posix_spawn_file_actions_addclose(&actions, outp[1]);
    if (!error) error = posix_spawn_file_actions_addclose(&actions, errp[1]);
    if (error) {
        posix_spawn_file_actions_destroy(&actions);
        closePipe(outp);
        closePipe(errp);
        return error;
    }
    std::vector<char*> argv;
    argv.push_back(command->program.data());
    for (auto& arg : command->args) argv.push_back(arg.data());
    argv.push_back(nullptr);
    pid_t pid = 0;
    error = posix_spawnp(&pid, command->program.c_str(), &actions, nullptr, argv.data(), environ);
    posix_spawn_file_actions_destroy(&actions);
    close(outp[1]);
    close(errp[1]);
    outp[1] = errp[1] = -1;
    if (error) {
        closePipe(outp);
        closePipe(errp);
        return error;
    }
    bool outOpen = true;
    bool errOpen = true;
    while (outOpen || errOpen) {
        pollfd fds[2];
        int count = 0;
        int outIndex = -1;
        int errIndex = -1;
        if (outOpen) {
            fds[count] = {outp[0], POLLIN, 0};
            outIndex = count++;
        }
        if (errOpen) {
            fds[count] = {errp[0], POLLIN, 0};
            errIndex = count++;
        }
        int ready = poll(fds, count, -1);
        if (ready < 0) {
            if (errno == EINTR) continue;
            error = errno;
            break;
        }
        if (outOpen && (fds[outIndex].revents & (POLLIN | POLLHUP | POLLERR))) {
            int got = appendRead(outp[0], command->out);
            if (got == 1) outOpen = false;
            else if (got) {
                error = got;
                break;
            }
        }
        if (errOpen && (fds[errIndex].revents & (POLLIN | POLLHUP | POLLERR))) {
            int got = appendRead(errp[0], command->err);
            if (got == 1) errOpen = false;
            else if (got) {
                error = got;
                break;
            }
        }
    }
    closePipe(outp);
    closePipe(errp);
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

int captureWindows(Command* command, int32_t* status) {
    SECURITY_ATTRIBUTES inherit{sizeof(SECURITY_ATTRIBUTES), nullptr, TRUE};
    HANDLE outRead = nullptr, outWrite = nullptr, errRead = nullptr, errWrite = nullptr;
    auto closeHandle = [](HANDLE& handle) {
        if (handle) {
            CloseHandle(handle);
            handle = nullptr;
        }
    };
    if (!CreatePipe(&outRead, &outWrite, &inherit, 0) || !CreatePipe(&errRead, &errWrite, &inherit, 0)) {
        int error = GetLastError() ? static_cast<int>(GetLastError()) : EINVAL;
        closeHandle(outRead);
        closeHandle(outWrite);
        closeHandle(errRead);
        closeHandle(errWrite);
        return error;
    }
    SetHandleInformation(outRead, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(errRead, HANDLE_FLAG_INHERIT, 0);
    std::string line = quoteArg(command->program);
    for (const auto& arg : command->args) {
        line.push_back(' ');
        line += quoteArg(arg);
    }
    STARTUPINFOA start{};
    start.cb = sizeof(start);
    start.dwFlags = STARTF_USESTDHANDLES;
    start.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
    start.hStdOutput = outWrite;
    start.hStdError = errWrite;
    PROCESS_INFORMATION info{};
    std::vector<char> mutableLine(line.begin(), line.end());
    mutableLine.push_back(0);
    BOOL started = CreateProcessA(nullptr, mutableLine.data(), nullptr, nullptr, TRUE, 0, nullptr, nullptr, &start, &info);
    closeHandle(outWrite);
    closeHandle(errWrite);
    if (!started) {
        int error = GetLastError() ? static_cast<int>(GetLastError()) : EINVAL;
        closeHandle(outRead);
        closeHandle(errRead);
        return error;
    }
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
    int error = 0;
    HANDLE readers[2] = {outRead, errRead};
    std::vector<uint8_t>* dests[2] = {&command->out, &command->err};
    bool open[2] = {true, true};
    while (open[0] || open[1]) {
        DWORD available = 0;
        bool progressed = false;
        for (int i = 0; i < 2; ++i) {
            if (!open[i]) continue;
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
            if (n == 0) {
                open[i] = false;
            } else {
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
                // Drain remaining bytes after the child exits.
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
    closeHandle(outRead);
    closeHandle(errRead);
    return error;
}
#endif
}

extern "C" const char* elite_get_env(const char* name, int32_t* found) noexcept {
    *found = 0;
    if (!name || !*name) return "";
    const char* value = std::getenv(name);
    if (!value) return "";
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

extern "C" int32_t elite_command_run(void* handle, int32_t* status) noexcept {
    *status = 0;
    auto* command = static_cast<Command*>(handle);
    if (!command || command->program.empty()) return EINVAL;
#ifdef _WIN32
    try {
        std::vector<const char*> argv;
        argv.push_back(command->program.c_str());
        for (auto& arg : command->args) argv.push_back(arg.c_str());
        argv.push_back(nullptr);
        auto code = _spawnvp(_P_WAIT, command->program.c_str(), argv.data());
        if (code < 0) return errno ? errno : EINVAL;
        *status = static_cast<int32_t>(code);
        return 0;
    } catch (...) {
        return ENOMEM;
    }
#else
    try {
        std::vector<char*> argv;
        argv.push_back(command->program.data());
        for (auto& arg : command->args) argv.push_back(arg.data());
        argv.push_back(nullptr);
        pid_t pid = 0;
        int error = posix_spawnp(&pid, command->program.c_str(), nullptr, nullptr, argv.data(), environ);
        if (error) return error;
        return waitStatus(pid, status);
    } catch (...) {
        return ENOMEM;
    }
#endif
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
