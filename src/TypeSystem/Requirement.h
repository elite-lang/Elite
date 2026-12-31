#pragma once
#include "IR/Type.h"

namespace Elite::TypeSystem {

// Requirements are checked in the generic declaration's import environment.
struct Requirement {
    enum class Kind { Policy, Member, Method, Implements, Operator };
    Kind kind;
    std::string name;
    const IR::Type* expected = nullptr;
    bool operator==(const Requirement&) const = default;
};
using Requirements = std::vector<Requirement>;
}
