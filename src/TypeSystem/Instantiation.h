#pragma once
#include "AST/Node.h"
#include "IR/Type.h"
#include <compare>
#include <map>
#include <stdexcept>
#include <variant>

namespace Elite::TypeSystem {
// Keys live in one compilation context. A declaration owns its identity;
// names and field layouts alone cannot distinguish nominal families.
struct InstanceKey {
    using Scalar = std::variant<int64_t, uint64_t, bool, std::string>;
    // Keep an evaluated argument's leaves together. Unresolved type syntax
    // must never compare equal to a string constant or a resolved type ID.
    using Argument = std::variant<uint64_t, std::vector<Scalar>, std::string>;
    AST::NodeRef declaration;
    std::vector<Argument> arguments;

    explicit InstanceKey(AST::NodeRef decl, const IR::Types& types = {}) : declaration(std::move(decl)) {
        for (auto type : types) bind(*type);
    }
    void bind(const IR::Type& type) { arguments.emplace_back(type.id); }
    auto operator<=>(const InstanceKey&) const = default;
};

// Each owner keeps its own cache. Recursive lookups see the provisional
// identity until the caller publishes the completed instance. A named
// specialization may shadow a canonical instance during construction only.
template<class T>
class InstanceCache {
    using Table = std::map<InstanceKey, T>;
    Table active, completed;

public:
    const T* find(const InstanceKey& key) const {
        if (auto it = active.find(key); it != active.end()) return &it->second;
        if (auto it = completed.find(key); it != completed.end()) return &it->second;
        return nullptr;
    }
    size_t size() const { return active.size() + completed.size(); }

    class Pending {
        InstanceCache& owner;
        typename Table::iterator it;
    public:
        Pending(InstanceCache& cache, InstanceKey key, T shell, const std::string& name) : owner(cache) {
            auto [pos, fresh] = owner.active.emplace(std::move(key), std::move(shell));
            if (!fresh) throw std::invalid_argument("Recursive named specialization: " + name);
            it = pos;
        }
        Pending(const Pending&) = delete;
        ~Pending() { if (it != owner.active.end()) owner.active.erase(it); }
        void publish(T value) {
            if (it == owner.active.end()) throw std::logic_error("Instance already published");
            auto entry = owner.active.extract(it);
            it = owner.active.end();
            entry.mapped() = std::move(value);
            if (!owner.completed.insert(std::move(entry)).inserted)
                throw std::logic_error("Duplicate canonical instance");
        }
    };
    Pending begin(InstanceKey key, T shell, const std::string& name) {
        return Pending(*this, std::move(key), std::move(shell), name);
    }
};
}
