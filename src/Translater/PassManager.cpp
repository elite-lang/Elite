#include "Diagnostic.h"
#include "VariableFlow.h"
#include "Elite/Translater/PassManager.h"
#include "IR/Traversal.h"
#include <algorithm>

namespace Elite::Translater {
void PassManager::add(std::string name, Transform pass, std::string pipeline) {
    if (name.empty() || pipeline.empty() || !pass)
        throw std::invalid_argument("Expected a named IR pass and pipeline");
    auto& stages = pipelines[pipeline];
    if (std::ranges::any_of(stages, [&](const Stage& s) { return s.name == name; }))
        throw std::invalid_argument("Duplicate IR pass " + pipeline + "/" + name);
    stages.push_back({std::move(name), std::move(pass)});
}

void PassManager::addCheck(std::string name, Check check, std::string pipeline) {
    if (!check) throw std::invalid_argument("Empty IR check");
    add(std::move(name), [check = std::move(check)](IR::IRContext&, ModuleAnalyses& a) -> const IR::Module& {
        check(a);
        return a.module();
    }, std::move(pipeline));
}

const IR::Module& PassManager::run(IR::IRContext& ctx, const IR::Module& input,
                                   const std::string& pipeline) const {
    auto it = pipelines.find(pipeline);
    if (it == pipelines.end()) throw std::invalid_argument("Unknown IR pipeline " + pipeline);
    ctx.check(input);
    IR::verify(input);
    ModuleAnalyses analyses(input);
    checkDefiniteAssignment(analyses);
    for (const auto& stage : it->second) {
        try {
            const auto& next = stage.apply(ctx, analyses);
            if (&next == &analyses.module()) continue;
            ctx.check(next);
            if (&next.symbol != &input.symbol) throw std::invalid_argument("Changed module identity");
            IR::verify(next);
            analyses.cache.clear();
            analyses.current = &next;
            checkDefiniteAssignment(analyses);
        } catch (const LocatedError&) {
            throw;
        } catch (const std::exception& error) {
            throw std::invalid_argument("IR pass " + pipeline + "/" + stage.name + ": " + error.what());
        }
    }
    return analyses.module();
}
}
