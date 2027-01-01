#pragma once
#include "IR/Symbol.h"
#include <variant>

namespace Elite::TypeSystem {

// Requirements are checked in the generic declaration's import environment.
struct Requirement {
    enum class Kind { Policy, Reflected, Member, Method, Implements, Operator };
    Kind kind;
    std::string name;
    const IR::Type* expected = nullptr;
    const IR::FunctionSymbol* predicate = nullptr;
    using Arguments = std::vector<std::variant<std::string, const IR::Type*, size_t>>;
    Arguments arguments{};
    std::vector<Requirement> children{};
    bool operator==(const Requirement&) const = default;
};
using Requirements = std::vector<Requirement>;
}
