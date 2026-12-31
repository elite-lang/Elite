#pragma once
#include "Sdf.h"

namespace Elite::Sdf {
void loadElite(Grammar& grammar, AstBindings& bindings);
Grammar::Parser eliteParser();
using Extensions = std::map<std::string, std::string>;
std::vector<std::string> packageImports(std::string text);
AST::NodeRef parseSource(const Grammar::Parser&, std::string text,
                         const std::filesystem::path& root, const std::filesystem::path& file,
                         const Extensions& extensions = {});

}
