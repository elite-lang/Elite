#pragma once
#include "AST/EliteNodes.h"

namespace Elite::OO {
// Expand source-unit declarations before Elite registers types and functions.
// '$' cannot occur in a source identifier.
AST::NodeRef expand(const AST::Registry&, AST::Program);
inline std::string projection(const std::string& from, const std::string& to) {
    return "$as$" + from + "$" + to;
}
}
