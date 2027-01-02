#include "stdlib_api.h"

#include <cstdio>

#ifdef ELITE_LLC
#include <cerrno>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <spawn.h>
#include <stdexcept>
#include <string>
#include <string_view>
#include <sys/wait.h>
#include <system_error>
#include <unistd.h>
#include <vector>

namespace EliteNative {
namespace fs = std::filesystem;

// Pass paths as individual arguments, including when they contain shell syntax.
void runTool(std::vector<std::string> args, bool llvm = false) {
    std::vector<char*> argv;
    for (auto& arg : args) argv.push_back(arg.data());
    argv.push_back(nullptr);

    std::vector<char*> env;
    std::string searchPath = "LD_LIBRARY_PATH=" ELITE_LLVM_LIBDIR;
    if (llvm) {
        for (char** item = environ; *item; ++item) {
            std::string_view value(*item);
            if (value.starts_with("LD_LIBRARY_PATH=")) {
                auto paths = value.substr(sizeof("LD_LIBRARY_PATH=") - 1);
                if (!paths.empty()) searchPath.append(":").append(paths);
            } else {
                env.push_back(*item);
            }
        }
        env.push_back(searchPath.data());
        env.push_back(nullptr);
    }
    pid_t pid;
    int error = posix_spawn(&pid, argv.front(), nullptr, nullptr, argv.data(), llvm ? env.data() : environ);
    if (error) throw std::system_error(error, std::generic_category(), args.front());
    int status;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) throw std::system_error(errno, std::generic_category(), args.front());
    }
    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0)
        throw std::runtime_error(args.front() + " failed (" +
            std::to_string(WIFEXITED(status) ? WEXITSTATUS(status) : -WTERMSIG(status)) + ")");
}

void emitObject(const char* ir, const fs::path& object, int level) {
    if (object.extension() == ".e" || (fs::exists(object) && !fs::is_regular_file(object)))
        throw std::invalid_argument("Invalid object output path");
    fs::create_directories(object.parent_path());
    auto pattern = (object.parent_path() / ".elite-XXXXXX").string();
    if (!mkdtemp(pattern.data()))
        throw std::system_error(errno, std::generic_category(), "Cannot stage object");
    struct TempDirectory {
        fs::path path;
        ~TempDirectory() {
            std::error_code ignored;
            fs::remove_all(path, ignored);
        }
    } temp{pattern};
    const auto source = (temp.path / "program.ll").string();
    const auto staged = (temp.path / "program.o").string();
    std::ofstream file;
    file.exceptions(std::ios::failbit | std::ios::badbit);
    file.open(source);
    file << ir;
    file.close();
    std::vector<std::string> args{ELITE_LLC, "-filetype=obj", "-relocation-model=pic", source, "-o", staged};
    if (level >= 0) args.push_back("-O" + std::to_string(level));
    runTool(std::move(args), true);
    fs::rename(staged, object);
}

void linkExecutable(const fs::path& object, const fs::path& output) {
    if (output.extension() == ".e" || (fs::exists(output) && !fs::is_regular_file(output)))
        throw std::invalid_argument("Invalid executable output path");
    if (!fs::is_regular_file(object))
        throw std::invalid_argument("Missing object file");
    // Stage on the destination filesystem so a failed build preserves the old executable.
    auto pattern = (output.parent_path() / ".elite-XXXXXX").string();
    if (!mkdtemp(pattern.data()))
        throw std::system_error(errno, std::generic_category(), "Cannot stage executable");
    struct TempDirectory {
        fs::path path;
        ~TempDirectory() {
            std::error_code ignored;
            fs::remove_all(path, ignored);
        }
    } temp{pattern};
    const auto binary = (temp.path / "program").string();
    if (auto triple = std::getenv("ELITE_TARGET_TRIPLE"); triple && *triple) {
        if (output.extension() == ".o" || output.extension() == ".obj") {
            fs::copy_file(object, binary);
        } else {
            auto linker = std::getenv("ELITE_TARGET_LINKER");
            if (!linker || !*linker) throw std::invalid_argument("Set ELITE_TARGET_LINKER or select .o output");
            runTool({linker, object.string(), "-o", binary});
        }
        fs::rename(binary, output);
        return;
    }
    runTool({ELITE_CXX, object.string(), "-Wl,--wrap=main", ELITE_RUNTIME, "-pthread",
             "-Wl,--as-needed", ELITE_COMPILER, "-o", binary});
    fs::rename(binary, output);
}

void buildExecutable(const char* ir, const fs::path& output, int level) {
    if (output.extension() == ".e" || (fs::exists(output) && !fs::is_regular_file(output)))
        throw std::invalid_argument("Invalid executable output path");
    auto pattern = (output.parent_path() / ".elite-XXXXXX").string();
    if (!mkdtemp(pattern.data()))
        throw std::system_error(errno, std::generic_category(), "Cannot stage executable");
    struct TempDirectory {
        fs::path path;
        ~TempDirectory() {
            std::error_code ignored;
            fs::remove_all(path, ignored);
        }
    } temp{pattern};
    const auto object = temp.path / "program.o";
    emitObject(ir, object, level);
    linkExecutable(object, output);
}

template<class Action>
int32_t nativeStatus(Action action) noexcept {
    try {
        action();
        return 0;
    } catch (const std::exception& error) {
        std::fprintf(stderr, "%s\n", error.what());
    } catch (...) {
        std::fputs("Native build failed\n", stderr);
    }
    return 1;
}
}
#endif

int32_t elite_emit_object(const char* ir, const char* path, int32_t level) noexcept {
#ifdef ELITE_LLC
    return EliteNative::nativeStatus([&] {
        if (!ir || !path || !*path) throw std::invalid_argument("Missing IR or output path");
        if (level < -1 || level > 3) throw std::invalid_argument("Invalid optimization level");
        EliteNative::emitObject(ir, std::filesystem::absolute(path), level);
    });
#else
    (void)ir;
    (void)path;
    (void)level;
    std::fputs("Native build requires Linux and LLVM 23 llc\n", stderr);
    return 1;
#endif
}

int32_t elite_link_executable(const char* object, const char* path) noexcept {
#ifdef ELITE_LLC
    return EliteNative::nativeStatus([&] {
        if (!object || !path || !*object || !*path) throw std::invalid_argument("Missing object or output path");
        EliteNative::linkExecutable(std::filesystem::absolute(object), std::filesystem::absolute(path));
    });
#else
    (void)object;
    (void)path;
    std::fputs("Native build requires Linux and LLVM 23 llc\n", stderr);
    return 1;
#endif
}

int32_t elite_build_executable(const char* ir, const char* path) noexcept {
    return elite_build_executable_opt(ir, path, -1);
}

int32_t elite_build_executable_opt(const char* ir, const char* path, int32_t level) noexcept {
#ifdef ELITE_LLC
    return EliteNative::nativeStatus([&] {
        if (!ir || !path || !*path) throw std::invalid_argument("Missing IR or output path");
        if (level < -1 || level > 3) throw std::invalid_argument("Invalid optimization level");
        EliteNative::buildExecutable(ir, std::filesystem::absolute(path), level);
    });
#else
    (void)ir;
    (void)path;
    (void)level;
    std::fputs("Native build requires Linux and LLVM 23 llc\n", stderr);
    return 1;
#endif
}
