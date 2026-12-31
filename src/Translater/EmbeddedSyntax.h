#pragma once
#include "AST/EliteNodes.h"

namespace Elite::Translater {
// Run a compiler-bundled generator before package resolution. Only trusted
// sources use this entry point. Results belong to the calling parser.
AST::Syntax expandEmbedded(const AST::Registry&, AST::Program, const std::string&,
                          const std::vector<AST::Syntax>&);
}
