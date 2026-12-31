#pragma once
#include "VariableFlow.h"

namespace Elite::Translater {
struct EscapeInfo {
    BindingSet addressed; // storage whose address may be observed
    BindingSet escapes;  // storage or reference values that may leave the frame
};
struct EscapeAnalysis {
    ByFunction<EscapeInfo> operator()(ModuleAnalyses&) const;
};

struct Interval {
    std::int64_t low, high;
    bool operator==(const Interval&) const = default;
};
using Ranges = std::map<const IR::VariableSymbol*, Interval>;
struct RangeFacts {
    // Missing point = infeasible path. Missing binding = unknown value.
    std::vector<std::optional<Ranges>> in, out;
};
struct RangeAnalysis {
    ByFunction<RangeFacts> operator()(ModuleAnalyses&) const;
};

// A load can occur on multiple cleanup edges. Replace it only if all
// feasible occurrences agree on the same singleton value.
struct ConstantPropagation {
    ByFunction<std::map<const IR::LoadExpr*, std::int64_t>> operator()(ModuleAnalyses&) const;
};
const IR::Module& propagateConstants(IR::IRContext&, ModuleAnalyses&);
void forEachValue(ModuleAnalyses&, const std::function<void(const VariableGraph::Point&,
                  std::optional<Interval>, bool escapes)>&);
}
