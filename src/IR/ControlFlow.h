#pragma once
#include "Declaration.h"

namespace Elite::IR {

// Statement-level CFG. Expressions are atomic. Each occurrence gets a vertex,
// so shared cleanups can have different continuations on different exits.
struct ControlFlow {
    using Index = std::size_t;
    struct Vertex {
        const IRNode* node; // null at the synthetic exit
        std::vector<Index> successors;
    };
    struct BlockEntries {
        const BlockStmt* block;
        std::vector<Index> statements;
        Index fallthrough;
    };
    std::vector<Vertex> vertices;
    std::vector<BlockEntries> blocks;
    Index entry;
    static constexpr Index exit = 0;
    explicit ControlFlow(const BlockStmt&);
    explicit ControlFlow(const BlockExpr&);
    std::vector<bool> reachable() const;
};

// A module analysis for the pass manager. Only functions with bodies have CFGs.
struct ControlFlowAnalysis {
    std::unordered_map<const FunctionSymbol*, ControlFlow> operator()(const Module&) const;
};
}
