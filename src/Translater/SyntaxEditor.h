#pragma once
#include "AST/EliteNodes.h"
#include <functional>
#include <optional>
#include <unordered_map>

namespace Elite::Translater {
namespace A = AST;

// Imported fragments can belong to a different parser registry. Revalidate
// them once in the editing registry, preserving shared children and ranges.
struct SyntaxEditor {
    static const A::Registry& registry() {
        static const auto result = [] {
            A::Registry r;
            A::registerEliteNodes(r);
            return r;
        }();
        return result;
    }

    const A::Registry& target = registry();
    // A rewrite returns a node already in the target registry, or null to visit its children.
    std::function<A::NodeRef(A::Syntax)> rewrite;
    std::optional<A::SourceRange> site;
    std::unordered_map<const A::Node*, A::NodeRef> copied;

    // For a round trip through another registry, untouched input fragments
    // can be restored directly, including their original source ranges.
    SyntaxEditor* restore = nullptr;

    A::NodeRef adopt(A::NodeRef node) {
        const auto& schema = node->schema();
        if (!rewrite && !site && &target.lookup(schema.kind) == &schema) return node;
        if (auto it = copied.find(node.get()); it != copied.end()) return it->second;
        if (rewrite) {
            if (auto replacement = rewrite(A::Syntax(node))) {
                copied.emplace(node.get(), replacement);
                return replacement;
            }
        }
        A::Fields fields;
        for (auto& field : schema.fields) {
            auto& slot = fields.emplace_back(node->get(field.name));
            if (field.type == A::Type::Child)
                for (auto& v : slot) v = A::Value(adopt(v.asChild()));
        }
        auto result = target.make(schema.kind, std::move(fields), site.value_or(node->source));
        if (restore) restore->copied.emplace(result.get(), node);
        copied.emplace(node.get(), result);
        return result;
    }
};
}
