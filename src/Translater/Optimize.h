#pragma once
#include "Elite/Translater/PassManager.h"

namespace Elite::Translater {
// Opt-in statement-level optimization. Register with PassManager::add.
const IR::Module& pruneUnreachable(IR::IRContext&, ModuleAnalyses&);
}
