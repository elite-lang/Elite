#pragma once
#include "Parser/EliteGrammar.h"

namespace fixtures {
inline Elite::Sdf::Grammar::Parser compile(bool power = false)
{
    if (!power) return Elite::Sdf::eliteParser();
    Elite::Sdf::Grammar grammar;
    Elite::Sdf::AstBindings bindings;
    Elite::Sdf::loadElite(grammar, bindings);
    auto root = grammar.loadFile(std::filesystem::path(ELITE_FIXTURES) / "Power.sdf3");
    bindings.constructors["Elite.Expr.Pow"] = {"Elite.BinaryExpr", {{"op", "**"}}};
    return grammar.compile(root, {}, bindings);
}
}
