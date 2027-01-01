#include "stdlib_api.h"
#include <algorithm>
#include <cerrno>
#include <filesystem>
#include <memory>
#include <string>
#include <vector>

namespace {
namespace fs = std::filesystem;
using Directory = std::vector<std::string>;

// Neither filesystem exceptions nor allocation failures may cross the JIT ABI.
template<class T, class F>
T checked(int32_t* code, T failure, F fn) noexcept {
    *code = 0;
    try {
        return fn();
    } catch (const std::system_error& e) {
        *code = e.code().value();
    } catch (const std::bad_alloc&) {
        *code = ENOMEM;
    } catch (...) {
        *code = EINVAL;
    }
    return failure;
}

const char* text(const std::string& s) {
    if (s.size() > INT32_MAX) throw std::system_error(ENAMETOOLONG, std::generic_category());
    return elite_string_slice(s.data(), static_cast<int32_t>(s.size()));
}

fs::path within(const fs::path& root, const fs::path& child) {
    if (child.has_root_path()) throw std::system_error(EINVAL, std::generic_category());
    auto base = fs::canonical(root);
    if (!fs::is_directory(base)) throw std::system_error(ENOTDIR, std::generic_category());
    auto resolved = fs::canonical(base / child);
    // Compare whole canonical components, so /project2 cannot match /project.
    if (std::mismatch(base.begin(), base.end(), resolved.begin(), resolved.end()).first != base.end())
        throw std::system_error(EACCES, std::generic_category());
    return resolved;
}
}

// Operation numbers are paired with the wrappers in library/std/modules/fs.e.
extern "C" const char* elite_fs_path(int32_t op, const char* a, const char* b, int32_t* code) noexcept {
    return checked(code, "", [&] {
        fs::path p(a);
        switch (op) {
        case 0: return text(fs::current_path().generic_string());
        case 1: return text((p / b).generic_string());
        case 2: return text(p.lexically_normal().generic_string());
        case 3: return text(p.parent_path().generic_string());
        case 4: return text(p.filename().generic_string());
        case 5: return text(p.extension().generic_string());
        case 6: return text(p.stem().generic_string());
        case 7: return text(fs::absolute(p).generic_string());
        case 8: return text(fs::canonical(p).generic_string());
        case 9: return text(within(p, b).generic_string());
        default: throw std::system_error(EINVAL, std::generic_category());
        }
    });
}

extern "C" int32_t elite_fs_kind(const char* path, int32_t follow, int32_t* code) noexcept {
    return checked(code, 0, [&] {
        auto status = follow ? fs::status(path) : fs::symlink_status(path);
        if (!fs::exists(status)) throw std::system_error(ENOENT, std::generic_category());
        if (fs::is_regular_file(status)) return 1;
        if (fs::is_directory(status)) return 2;
        if (fs::is_symlink(status)) return 3;
        return 4;
    });
}

extern "C" int64_t elite_fs_size(const char* path, int32_t* code) noexcept {
    return checked(code, int64_t{-1}, [&] {
        auto n = fs::file_size(path);
        if (n > INT64_MAX) throw std::system_error(EOVERFLOW, std::generic_category());
        return static_cast<int64_t>(n);
    });
}

extern "C" void* elite_fs_list(const char* path, int32_t* count, int32_t* code) noexcept {
    *count = 0;
    return checked<void*>(code, nullptr, [&] {
        auto names = std::make_unique<Directory>();
        for (const auto& entry : fs::directory_iterator(path)) {
            if (names->size() == INT32_MAX) throw std::system_error(EOVERFLOW, std::generic_category());
            names->push_back(entry.path().filename().generic_string());
        }
        std::sort(names->begin(), names->end());
        *count = static_cast<int32_t>(names->size());
        return names.release();
    });
}

extern "C" void* elite_fs_walk(const char* path, int32_t* count, int32_t* code) noexcept {
    *count = 0;
    return checked<void*>(code, nullptr, [&] {
        auto root = fs::path(path);
        auto names = std::make_unique<Directory>();
        for (const auto& entry : fs::recursive_directory_iterator(root)) {
            if (names->size() == INT32_MAX) throw std::system_error(EOVERFLOW, std::generic_category());
            names->push_back(fs::relative(entry.path(), root).generic_string());
        }
        std::sort(names->begin(), names->end());
        *count = static_cast<int32_t>(names->size());
        return names.release();
    });
}

extern "C" const char* elite_fs_entry(void* handle, int32_t index) noexcept {
    auto* names = static_cast<Directory*>(handle);
    if (!names || index < 0 || static_cast<size_t>(index) >= names->size()) return "";
    auto& name = (*names)[index];
    return elite_string_slice(name.data(), static_cast<int32_t>(name.size()));
}

extern "C" void elite_fs_release(void* handle) noexcept {
    delete static_cast<Directory*>(handle);
}

extern "C" int32_t elite_fs_change(int32_t op, const char* a, const char* b) noexcept {
    int32_t code;
    checked(&code, false, [&] {
        switch (op) {
        case 0: fs::create_directories(a); break;
        case 1:
            if (!fs::remove(a)) throw std::system_error(ENOENT, std::generic_category());
            break;
        case 2: fs::rename(a, b); break;
        case 3: fs::copy_file(a, b); break;
        default: throw std::system_error(EINVAL, std::generic_category());
        }
        return true;
    });
    return code;
}
