#pragma once
#include "Declaration.h"

namespace Elite::IR {
struct Layout {
    std::uint64_t size;
    std::uint64_t alignment;
    std::vector<std::uint64_t> offsets;
};

// Reflect the configured target layout, or the native ABI for host builds.
Layout nativeLayout(const Type&);
std::string typeName(const Type&);
const Type* builtinType(TypeContext&, const std::string&);
}
