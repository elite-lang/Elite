#pragma once
#include "Sdf.h"
#include <set>

namespace Elite::IR { class TypeContext; }
namespace Elite::Translater { struct TemplateEvaluation; }
namespace Elite::Sdf {
void loadElite(Grammar& grammar, AstBindings& bindings);
Grammar::Parser eliteParser();
struct TemplateImports {
    const Translater::TemplateEvaluation* evaluation = nullptr;
    std::map<std::string, std::vector<AST::NodeRef>> declarations;
    std::set<std::string> stablePackages;
    std::map<std::string, std::string> importedTypes;
    std::set<std::string> standardProviders;
};
AST::NodeRef specializeStandard(const Grammar::Parser&, AST::NodeRef, const TemplateImports&, IR::TypeContext&);
inline constexpr std::string_view instancePrefix = "$std$";
AST::NodeRef standardInstance(const Grammar::Parser&, const std::string&, IR::TypeContext&);

using Extensions = std::map<std::string, std::string>;
struct PackageImport { std::string name; size_t offset; };
std::vector<PackageImport> packageImportSites(std::string text);
std::vector<std::string> packageImports(std::string text);
AST::NodeRef parseSource(const Grammar::Parser&, std::string text,
                         const std::filesystem::path& root, const std::filesystem::path& file,
                         const Extensions& extensions = {});

}
