#pragma once
#include "Statement.h"
#include <string_view>

namespace Elite::IR {
// Keep diagnostic dumps and compile-time reflection in sync.
inline std::string_view operationName(UnaryOp op) {
    static constexpr std::string_view names[] = {"Negate", "Not", "Complement", "Length"};
    auto index = static_cast<size_t>(op);
    return index < std::size(names) ? names[index] : std::string_view{};
}

inline std::string_view operationName(BinaryOp op) {
    static constexpr std::string_view names[] = {"Power", "Add", "Subtract", "Multiply", "Divide", "Remainder", "BitAnd", "BitOr", "BitXor", "ShiftLeft", "ShiftRight"};
    auto index = static_cast<size_t>(op);
    return index < std::size(names) ? names[index] : std::string_view{};
}

inline std::string_view operationName(CompareOp op) {
    static constexpr std::string_view names[] = {"Equal", "NotEqual", "Less", "LessEqual", "Greater", "GreaterEqual"};
    auto index = static_cast<size_t>(op);
    return index < std::size(names) ? names[index] : std::string_view{};
}

inline std::string_view operationName(LogicalOp op) {
    static constexpr std::string_view names[] = {"And", "Or"};
    auto index = static_cast<size_t>(op);
    return index < std::size(names) ? names[index] : std::string_view{};
}

inline std::string_view operationName(Conversion op) {
    static constexpr std::string_view names[] = {"Numeric", "BitCast", "Upcast", "Interface"};
    auto index = static_cast<size_t>(op);
    return index < std::size(names) ? names[index] : std::string_view{};
}

inline std::string_view operationName(PointerOp op) {
    static constexpr std::string_view names[] = {"Add", "Subtract", "Difference"};
    auto index = static_cast<size_t>(op);
    return index < std::size(names) ? names[index] : std::string_view{};
}

inline std::string_view operationName(WhileStmt::Test op) {
    static constexpr std::string_view names[] = {"While", "DoWhile", "DoUntil"};
    auto index = static_cast<size_t>(op);
    return index < std::size(names) ? names[index] : std::string_view{};
}

}
