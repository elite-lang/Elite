#pragma once
#include "IR/Declaration.h"
#include <any>
#include <functional>
#include <map>
#include <typeindex>

namespace Elite::Translater {

// One cache per run and module version. Analysis types expose a const-callable
// operator()(const IR::Module&) returning a copyable result by value.
class ModuleAnalyses {
    friend class PassManager;
    const IR::Module* current;
    std::map<std::type_index, std::any> cache;
    explicit ModuleAnalyses(const IR::Module& module) : current(&module) {}
public:
    ModuleAnalyses(const ModuleAnalyses&) = delete;
    ModuleAnalyses& operator=(const ModuleAnalyses&) = delete;
    const IR::Module& module() const { return *current; }

    template<class Analysis>
    const auto& get() {
        using Result = std::invoke_result_t<Analysis, const IR::Module&>;
        static_assert(std::is_copy_constructible_v<Result> && !std::is_reference_v<Result>);
        auto key = std::type_index(typeid(Analysis));
        auto it = cache.find(key);
        if (it == cache.end())
            it = cache.emplace(key, std::make_any<Result>(Analysis{}(*current))).first;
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
