#pragma once
#include "IR/Declaration.h"
#include <any>
#include <functional>
#include <map>
#include <typeindex>

namespace Elite::Translater {

// One cache per run and module version. Analysis types expose a const-callable
// operator()(const IR::Module&) or operator()(ModuleAnalyses&) for dependencies.
class ModuleAnalyses {
    friend class PassManager;
    const IR::Module* current;
    std::map<std::type_index, std::any> cache;
public:
    // A verifier outside a pass pipeline can own a cache for a frozen module.
    // Only PassManager can advance a snapshot and invalidate its dependencies.
    explicit ModuleAnalyses(const IR::Module& module) : current(&module) {}
    ModuleAnalyses(const ModuleAnalyses&) = delete;
    ModuleAnalyses& operator=(const ModuleAnalyses&) = delete;
    const IR::Module& module() const { return *current; }

    template<class Analysis>
    const auto& get() {
        auto compute = [&]() -> decltype(auto) {
            if constexpr (std::is_invocable_v<Analysis, ModuleAnalyses&>) return Analysis{}(*this);
            else return Analysis{}(*current);
        };
        using Result = decltype(compute());
        static_assert(std::is_copy_constructible_v<Result> && !std::is_reference_v<Result>);
        auto [it, fresh] = cache.try_emplace(std::type_index(typeid(Analysis)));
        if (fresh) {
            try { it->second = std::make_any<Result>(compute()); }
            catch (...) { cache.erase(it); throw; }
        } else if (!it->second.has_value()) {
            throw std::logic_error("Cyclic module analysis dependency");
        }
        return std::any_cast<const Result&>(it->second);
    }
};

class PassManager {
public:
    using Transform = std::function<const IR::Module&(IR::IRContext&, ModuleAnalyses&)>;
    using Check = std::function<void(ModuleAnalyses&)>;
    // The module pipeline runs after translation, including late specializations.
    void add(std::string name, Transform pass, std::string pipeline = "module");
    void addCheck(std::string name, Check check, std::string pipeline = "module");
    const IR::Module& run(IR::IRContext&, const IR::Module&, const std::string& pipeline = "module") const;
private:
    struct Stage { std::string name; Transform apply; };
    std::map<std::string, std::vector<Stage>> pipelines{{"module", {}}};
};
}
