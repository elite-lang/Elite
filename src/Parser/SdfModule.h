#pragma once

#include "Sdf.h"
#include <set>

namespace Elite::Sdf {
using Words = std::vector<std::string>;
struct Line {
    Declaration at;
    std::string section;
    Words words;
};
struct Module {
    Declaration header;
    std::map<std::string, Declaration> imports;
    Words starts;
    Declaration startDeclaration;
    std::set<std::string> sorts;
    std::vector<Line> lines;
};

Module readModule(SourceView source);
} // namespace Elite::Sdf
