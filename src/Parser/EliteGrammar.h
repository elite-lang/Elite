#pragma once
#include "Sdf.h"

namespace Elite::Sdf {
void loadElite(Grammar& grammar, AstBindings& bindings);
Grammar::Parser eliteParser();
Grammar::Parser ownershipParser();
}
