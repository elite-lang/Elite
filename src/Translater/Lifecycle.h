#pragma once
#include "IR/Declaration.h"
#include <map>

namespace Elite::Translater {

// Annotation spellings are local to a source unit. Only resolved operations
// travel with a record, keyed by its canonical type in this compilation.
class Lifecycle {
public:
    enum class Event { Created, Copied, Moved, Exit };

    void declare(const std::string& name, const std::string& event,
                 const std::string& policy, std::int64_t priority) {
        static const std::map<std::string, Event> events{
            {"onBindingCreated", Event::Created}, {"onBindingCopied", Event::Copied},
            {"onBindingMoved", Event::Moved}, {"onScopeExit", Event::Exit}
        };
        if (name == "public" || name == "private" || name == "comptime")
            throw std::invalid_argument("Reserved modifier: @" + name);
        auto it = events.find(event);
        if (it == events.end()) throw std::invalid_argument("Unknown lifecycle event: " + event);
        if (policy != "exclusive" && policy != "compose")
            throw std::invalid_argument("Unknown lifecycle policy: " + policy);
        if (!annotations.emplace(name, Rule{it->second, policy == "exclusive", priority}).second)
            throw std::invalid_argument("Duplicate lifecycle annotation: @" + name);
    }

    bool declared(const std::string& name) const { return annotations.contains(name); }

    bool copying(const std::string& name) const {
        auto& rule = annotations.at(name);
        return rule.event == Event::Copied && rule.exclusive;
    }

    void bind(const std::string& name, const IR::StructType& type, const IR::FunctionSymbol& fn) {
        const auto& rule = annotations.at(name);
        auto& group = bindings[&type][rule.event];
        if (!group.handlers.empty() && (rule.exclusive || group.exclusive))
            throw std::invalid_argument("Exclusive lifecycle conflict for " + type.symbol.name +
                ": " + group.handlers.begin()->second->name + " and " + fn.name);
        if (!group.handlers.emplace(rule.priority, &fn).second)
            throw std::invalid_argument("Duplicate lifecycle priority " + std::to_string(rule.priority) +
                                        " for " + type.symbol.name);
        group.exclusive = rule.exclusive;
    }

    void importBindings(const Lifecycle& dependency) {
        // Only the defining unit can bind a type, so repeated imports through
        // different paths always refer to the same complete set of handlers.
        bindings.insert(dependency.bindings.begin(), dependency.bindings.end());
    }

    using Handlers = std::map<std::int64_t, const IR::FunctionSymbol*>;
    const Handlers& handlers(const IR::Type& type, Event event) const {
        static const Handlers empty;
        auto it = bindings.find(&type);
        if (it == bindings.end()) return empty;
        auto group = it->second.find(event);
        if (group != it->second.end()) return group->second.handlers;
        // An exclusive release needs an explicit acquisition protocol.
        auto exit = it->second.find(Event::Exit);
        if (event == Event::Copied && exit != it->second.end() && exit->second.exclusive)
            throw std::invalid_argument("Copy of managed value requires onBindingCopied");
        return empty;
    }

    bool empty() const { return bindings.empty(); }
    bool contains(const IR::Type& type) const { return bindings.contains(&type); }

private:
    struct Rule { Event event; bool exclusive; std::int64_t priority; };
    struct Group { bool exclusive = false; Handlers handlers; };
    std::map<std::string, Rule> annotations;
    std::map<const IR::Type*, std::map<Event, Group>> bindings;
};
}
