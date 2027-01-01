#pragma once
#include "Sdf.h"

namespace Elite::Sdf {
void loadElite(Grammar& grammar, AstBindings& bindings);
Grammar::Parser eliteParser();
using TemplateImports = std::map<std::string, std::vector<AST::NodeRef>>;
AST::NodeRef specializeStandard(const Grammar::Parser&, AST::NodeRef, const TemplateImports&);

using Extensions = std::map<std::string, std::string>;
struct PackageImport { std::string name; size_t offset; };
std::vector<PackageImport> packageImportSites(std::string text);
std::vector<std::string> packageImports(std::string text);
AST::NodeRef parseSource(const Grammar::Parser&, std::string text,
                         const std::filesystem::path& root, const std::filesystem::path& file,
                         const Extensions& extensions = {});

}
