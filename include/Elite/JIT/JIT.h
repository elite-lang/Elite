#pragma once
#include <cstdint>
#include <memory>
#include <span>
#include <string_view>
#include <type_traits>
#include <vector>

namespace Elite::IR { struct Module; }

namespace Elite::JIT {
// Executes trusted code in this process. One engine owns one compiled module.
class Engine {
public:
    explicit Engine(std::string_view assembly);
    explicit Engine(const IR::Module& module, std::span<const IR::Module* const> dependencies = {},
                    std::string_view library = {}, int level = 0);
    ~Engine();

    template<class Result = std::int32_t, class... Args>
    Result run(std::string_view name = "main", Args... args) {
        auto address = lookup(name, kind<Result>(), {kind<Args>()...});
        return reinterpret_cast<Result (*)(Args...)>(address)(args...);
    }

private:
    enum class Kind { Void, I32, I64, Float, Double, Pointer, Unsupported };
    template<class T>
    static constexpr Kind kind() {
        if constexpr (std::is_void_v<T>) return Kind::Void;
        else if constexpr (std::is_pointer_v<T>) return Kind::Pointer;
        else if constexpr (std::is_same_v<T, float>) return Kind::Float;
        else if constexpr (std::is_same_v<T, double>) return Kind::Double;
        else if constexpr (std::is_integral_v<T> && sizeof(T) == 4) return Kind::I32;
        else if constexpr (std::is_integral_v<T> && sizeof(T) == 8) return Kind::I64;
        else static_assert(!sizeof(T), "Unsupported JIT argument or return type");
    }

    struct Impl;
    std::unique_ptr<Impl> impl;
    std::uintptr_t lookup(std::string_view name, Kind result, std::vector<Kind> args);
};
}
