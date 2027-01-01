#pragma once
#include "Sdf.h"
#include <algorithm>

namespace Elite::Sdf {
// Compute byte coordinates only on the failure path. The normal imploder
// indexes line starts once for the entire tree.
inline AST::SourceRange inputRange(std::string_view input, size_t begin, size_t end) {
    auto prefix = input.substr(0, begin);
    auto line = 1 + std::count(prefix.begin(), prefix.end(), '\n');
    auto newline = prefix.rfind('\n');
    auto start = newline == prefix.npos ? 0 : newline + 1;
    return {begin, end, static_cast<unsigned>(line), static_cast<unsigned>(begin - start + 1)};
}

struct InputError : ParseError {
    AST::SourceRange range;
    InputError(const std::string& message, AST::SourceRange at) : ParseError(message), range(at) {}
};
}
