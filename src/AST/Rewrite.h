#pragma once
#include "EliteNodes.h"
#include <functional>

namespace Elite::AST {

// Walk occurrences, not identities. The same subtree can have different
// meanings in different fields. Only rebuild paths containing a change.
struct Rewrite {
    const Registry& registry;
    struct Edge {
        const Schema* parent = nullptr;
        const Field* field = nullptr;
    };
    using Rule = std::function<NodeRef(Syntax, Edge)>;
    Rule before, after;
    std::function<bool(Syntax)> descend;

    NodeRef visit(NodeRef node) const { return visit(node, {}); }
private:
    NodeRef visit(NodeRef node, Edge edge) const {
        if (before) node = before(Syntax(node), edge);
        if (!descend || descend(Syntax(node))) {
            const auto& schema = node->schema();
            for (auto& field : schema.fields) {
                if (field.type != Type::Child) continue;
                auto slot = node->get(field.name);
                bool changed = false;
                for (auto& item : slot) {
                    auto next = visit(item.asChild(), {&schema, &field});
                    if (next == item.asChild()) continue;
                    item = Value(next);
                    changed = true;
                }
                if (changed) node = registry.replace(*node, field.name, std::move(slot));
            }
        }
        return after ? after(Syntax(node), edge) : node;
    }
};
}
