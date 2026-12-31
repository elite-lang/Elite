#pragma once
#include "AST/Node.h"
#include <optional>

namespace Elite::IR {
// Front-end IR before name resolution. Operand indices refer to earlier values.
enum class Op { Integer, Name, Add, Multiply, Power, Literal, Unary, Postfix, Binary, Assign, Member, Index, Slice, Allocate, Free, List, NamedArg, Call, BeginBlock, EndBlock, Return };
struct Instruction {
    Op op;
    std::optional<size_t> result;
    std::string literal;
    std::vector<size_t> operands;
};
using Program = std::vector<Instruction>;
Program lower(AST::NodeRef root);
std::string print(const Program& program);
}
