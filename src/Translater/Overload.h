#pragma once
#include "IR/Symbol.h"
#include <algorithm>
#include <set>
#include <stdexcept>

namespace Elite::Translater {

inline bool isOperator(const std::string& name) {
    return !name.empty() && name.find_first_not_of("!%&*+-/<=>?@^|~") == std::string::npos;
}

inline void validateOperator(const std::string& op, const IR::FunctionType& sig) {
    using K = IR::TypeKind;
    static const std::set<std::string> reserved{
        "=", "+=", "-=", "*=", "/=", "%=", "&&", "||", "++", "--", "&=", "|=", "^=", "<<=", ">>="};
    static const std::set<std::string> comparisons{"==", "!=", "<", "<=", ">", ">="};
    static const std::set<std::string> binary{"*", "/", "%", "**", "&", "|", "^", "<<", ">>"};
    const auto n = sig.parameters.size();
    if (reserved.contains(op) || n < 1 || n > 2 ||
        (n == 1 && (binary.contains(op) || comparisons.contains(op))) ||
        (n == 2 && (op == "!" || op == "~")))
        throw std::invalid_argument("Invalid operator or arity: " + op);
    if (comparisons.contains(op) && sig.result.kind != K::Bool)
        throw std::invalid_argument("Comparison must return Bool: " + op);
    if ((comparisons.contains(op) || binary.contains(op) || op == "+" || op == "-" || op == "!" || op == "~") &&
        std::ranges::none_of(sig.parameters, [](auto t) {
            return t->kind == K::Struct || t->kind == K::Enum;
        }))
        throw std::invalid_argument("Cannot overload built-in operator: " + op);
}

// C identifiers, independent of declaration order and return type.
inline std::string encodeName(const std::string& text) {
    std::string out;
    for (unsigned char ch : text) {
        constexpr auto digits = "0123456789abcdef";
        out += digits[ch >> 4];
        out += digits[ch & 15];
    }
    return out;
}

inline std::string encodeType(const IR::Type& type) {
    using namespace IR;
    if (auto t = dynamic_cast<const IntegerType*>(&type))
        return (t->isSigned ? "i" : "u") + std::to_string(t->bits);
    if (auto t = dynamic_cast<const FloatType*>(&type)) return "f" + std::to_string(t->bits);
    if (auto t = dynamic_cast<const PointerType*>(&type)) return (t->writable ? "p" : "q") + encodeType(t->element);
    if (auto t = dynamic_cast<const HeapArrayType*>(&type))
        return "h" + std::to_string(t->rank) + encodeType(t->element);
    if (auto t = dynamic_cast<const ArrayType*>(&type)) {
        std::string result = "a";
        for (auto dim : t->shape) result += std::to_string(dim) + "x";
        return result + encodeType(t->element);
    }
    if (auto t = dynamic_cast<const FunctionType*>(&type)) {
        std::string result = t->convention == Convention::CPointer ? "pfn" : t->convention == Convention::C ? "c" : "e";
        for (auto arg : t->parameters) result += "_" + encodeType(*arg);
        return result + "_r" + encodeType(t->result);
    }
    auto nominal = [](const TypeSymbol& symbol) {
        return "n" + encodeName(symbol.owner ? symbol.owner->name : "") + "_" + encodeName(symbol.name);
    };
    if (auto t = dynamic_cast<const StructType*>(&type)) return nominal(t->symbol);
    if (auto t = dynamic_cast<const EnumType*>(&type)) return nominal(t->symbol);
    return "k" + std::to_string(static_cast<int>(type.kind));
}

inline std::string mangle(const std::string& name, const IR::Types& params) {
    auto result = isOperator(name) ? "elite_op_" + encodeName(name) : "elite_fn_" + encodeName(name);
    for (auto param : params) result += "_" + encodeType(*param);
    return result;
}
}
