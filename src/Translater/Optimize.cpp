#include "Optimize.h"
#include "IR/ControlFlow.h"
#include "IR/Schema.h"
#include <algorithm>

namespace Elite::Translater {
const IR::Module& pruneUnreachable(IR::IRContext& ctx, ModuleAnalyses& analyses) {
    using namespace IR;
    // Structured blocks have a single entry. Keep the longest reachable
    // prefix across occurrences of a shared block, including cleanup edges.
    struct Live { size_t prefix = 0; bool fallthrough = false; };
    std::unordered_map<const BlockStmt*, Live> live;
    for (const auto& [function, graph] : analyses.get<ControlFlowAnalysis>()) {
        auto reachable = graph.reachable();
        for (const auto& entries : graph.blocks) {
            auto& info = live[entries.block];
            for (size_t i = 0; i < entries.statements.size(); ++i)
                if (reachable[entries.statements[i]]) info.prefix = std::max(info.prefix, i + 1);
            info.fallthrough |= reachable[entries.fallthrough];
        }
    }
    const auto& result = rewriteWithOriginal(ctx, analyses.module(),
        [&](const IRNode& old, const IRNode& rebuilt) -> const IRNode& {
            auto it = live.find(dynamic_cast<const BlockStmt*>(&old));
            if (it == live.end()) return rebuilt;
            const auto& block = static_cast<const BlockStmt&>(rebuilt);
            auto [count, falls] = it->second;
            if (count == block.statements.size() && (falls || block.onFallthrough.empty())) return rebuilt;
            auto origin = old.origin;
            origin.generatedFrom = old.id;
            Statements items(block.statements.begin(), block.statements.begin() + count);
            return ctx.create<BlockStmt>(std::move(origin), std::move(items),
                                         falls ? block.onFallthrough : Cleanups{});
        });
    return static_cast<const Module&>(result);
}
}
