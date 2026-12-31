#pragma once
#include "Elite/Translater/PassManager.h"
#include "IR/DataFlow.h"
#include <set>

namespace Elite::Translater {
using BindingSet = std::set<const IR::VariableSymbol*>;
using PointSet = std::set<size_t>;
template<class T> using ByFunction = std::map<const IR::FunctionSymbol*, T>;

// Point IDs are local to a function. Distinct executions of a shared cleanup
// on different CFG edges have distinct IDs even when their node is identical.
struct VariableGraph {
    enum class Kind { Boundary = 0, Declare = 1, Define = 2, Read = 3, Address = 4, PartialWrite = 5 };
    struct Point {
        Kind kind;
        const IR::IRNode* node;
        const IR::VariableSymbol* binding;
    };
    std::vector<Point> points;
    IR::FlowEdges edges;
    struct Assumption { const IR::ValueExpr* condition; bool truth; };
    std::map<size_t, Assumption> assumptions;
    size_t entry = 0;
};
struct VariableAccessAnalysis {
    ByFunction<VariableGraph> operator()(ModuleAnalyses&) const;
};

struct VariableSets {
    std::vector<std::optional<BindingSet>> in, out;
};
struct DefiniteAssignment {
    ByFunction<VariableSets> operator()(ModuleAnalyses&) const;
};
struct Liveness {
    ByFunction<VariableSets> operator()(ModuleAnalyses&) const;
};
struct DefinitionLinks {
    using Sites = std::map<const IR::VariableSymbol*, PointSet>;
    std::vector<std::optional<Sites>> in;
    // Indexed by access occurrence. Empty for unreachable points.
    std::vector<PointSet> useDefs, defUses;
};
struct ReachingDefinitions {
    ByFunction<DefinitionLinks> operator()(ModuleAnalyses&) const;
};

void checkDefiniteAssignment(ModuleAnalyses&);
void checkDefiniteAssignment(const IR::BlockStmt&);
void forEachAccess(ModuleAnalyses&, const std::function<void(const VariableGraph::Point&,
                   bool assigned, bool liveAfter, size_t definitions, size_t uses)>&);

// Version IDs index versions. Point IDs index the corresponding VariableGraph.
struct VariableSSA {
    struct Version {
        const IR::VariableSymbol* binding;
        size_t point;
        std::map<size_t, size_t> incoming; // phi predecessor -> version, empty for writes
        PointSet reads;
        std::set<size_t> phiUsers; // version IDs
    };
    std::vector<Version> versions;
    std::vector<std::optional<size_t>> readVersion, writeVersion;
    IR::FlowEdges predecessors; // reachable edges only
    BindingSet excluded;
};
struct SSAAnalysis {
    ByFunction<VariableSSA> operator()(ModuleAnalyses&) const;
};
}
