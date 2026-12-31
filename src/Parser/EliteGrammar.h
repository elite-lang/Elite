#pragma once
#include "Sdf.h"

namespace Elite::Sdf {
void loadElite(Grammar& grammar, AstBindings& bindings);
Grammar::Parser eliteParser();
AST::NodeRef specializeStandard(const Grammar::Parser&, AST::NodeRef);
AST::NodeRef parseSource(const Grammar::Parser&, std::string text,
                         const std::filesystem::path& root, const std::filesystem::path& file);

Grammar::Parser ownershipParser();
}
