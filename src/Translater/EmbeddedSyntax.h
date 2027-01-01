#pragma once
#include "AST/EliteNodes.h"

namespace Elite::Translater {
// Run a compiler-bundled generator before package resolution. Only trusted
// sources use this entry point. Results belong to the calling parser.
AST::Program expandEmbedded(const AST::Registry&, AST::Program rules, AST::Program source);
}
