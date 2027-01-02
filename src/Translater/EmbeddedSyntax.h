#pragma once
#include "AST/EliteNodes.h"

namespace Elite::Translater {
// Only compiler-bundled rules may use this interface. Inputs are quoted
// individually and the result belongs to the calling parser.
AST::Syntax invokeEmbedded(const AST::Registry&, AST::Program rules, const std::string& entry,
                           const std::vector<AST::Syntax>& inputs);
AST::Program expandEmbedded(const AST::Registry&, AST::Program rules, AST::Program source);
}
