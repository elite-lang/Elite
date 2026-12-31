#pragma once
#include "Parser/Sdf.h"

namespace fixtures {
inline Elite::Sdf::Grammar::Parser compile(bool power = false)
{
    const std::filesystem::path directory(ELITE_FIXTURES);
    Elite::Sdf::Grammar grammar;
    auto root = grammar.loadFile(directory / "Elite.sdf3");
    Elite::Sdf::AstBindings bindings;
    auto bind = [&](std::string name, std::string kind, std::string op) {
        bindings.constructors["Elite.Expr." + name] = {"Elite." + kind, {{"op", op}}};
    };
    bind("Increment", "PostfixExpr", "++");
    bind("Decrement", "PostfixExpr", "--");
    bind("Negate", "UnaryExpr", "-");
    bind("Positive", "UnaryExpr", "+");
    bind("Not", "UnaryExpr", "!");
    bind("Complement", "UnaryExpr", "~");
    bind("Multiply", "BinaryExpr", "*");
    bind("Divide", "BinaryExpr", "/");
    bind("Remainder", "BinaryExpr", "%");
    bind("Add", "BinaryExpr", "+");
    bind("Subtract", "BinaryExpr", "-");
    bind("ShiftLeft", "BinaryExpr", "<<");
    bind("ShiftRight", "BinaryExpr", ">>");
    bind("Less", "BinaryExpr", "<");
    bind("LessEqual", "BinaryExpr", "<=");
    bind("Greater", "BinaryExpr", ">");
    bind("GreaterEqual", "BinaryExpr", ">=");
    bind("Equal", "BinaryExpr", "==");
    bind("Different", "BinaryExpr", "!=");
    bind("BitAnd", "BinaryExpr", "&");
    bind("BitXor", "BinaryExpr", "^");
    bind("BitOr", "BinaryExpr", "|");
    bind("And", "BinaryExpr", "&&");
    bind("Or", "BinaryExpr", "||");
    bind("Assign", "AssignExpr", "=");
    bind("AddAssign", "AssignExpr", "+=");
    bind("SubAssign", "AssignExpr", "-=");
    bind("MulAssign", "AssignExpr", "*=");
    bind("DivAssign", "AssignExpr", "/=");
    bind("ModAssign", "AssignExpr", "%=");
    bindings.constructors["Elite.Expr.True"] = {"Elite.BoolLiteral", {{"value", "1"}}};
    bindings.constructors["Elite.Expr.False"] = {"Elite.BoolLiteral", {{"value", "0"}}};
    bindings.constructors["Elite.Stmt.FunctionDecl"] = {"Elite.FunctionDecl", {}, {0, 2, 1, 3, 4}};
    if (power) {
        root = grammar.loadFile(directory / "Power.sdf3");
        bindings.constructors["Elite.Expr.Pow"] = {"Elite.BinaryExpr", {{"op", "**"}}};
    }
    return grammar.compile(root, {}, bindings);
}

}
