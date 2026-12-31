#pragma once
#include "Node.h"

namespace Elite::AST {
void appendQuoted(std::string& out, const std::string& text);
std::string print(const Node& node);
}
