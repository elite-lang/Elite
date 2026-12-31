#pragma once
#include "Declaration.h"

namespace Elite::IR {
struct Layout {
    std::uint64_t size;
    std::uint64_t alignment;
    std::vector<std::uint64_t> offsets;
};

// The CLI and JIT currently target the host. Never use this for a foreign ABI.
Layout nativeLayout(const Type&);
std::string typeName(const Type&);
const Type* builtinType(TypeContext&, const std::string&);
}
