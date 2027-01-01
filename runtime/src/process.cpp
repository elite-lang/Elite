#include "stdlib_api.h"
#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#ifdef _WIN32
#include <process.h>
#else
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>
extern char** environ;
#endif

namespace {
struct Command {
    std::string program;
    std::vector<std::string> args;
};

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

extern "C" void elite_command_release(void* handle) noexcept {
    delete static_cast<Command*>(handle);
}
