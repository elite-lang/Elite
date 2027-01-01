#pragma once
#include "Extension.h"
#include "Traversal.h"
#include <optional>
#include <string_view>
#include <span>

namespace Elite::IR {

// Internal tags only. Do not persist numeric values in packages.
enum class NodeKind {
#define ELITE_IR_NODE(T, ...) T,
#include "Nodes.def"
#undef ELITE_IR_NODE
};

NodeKind kindOf(const IRNode&);
std::string_view nodeName(NodeKind);
std::size_t kindCount();
NodeKind kindAt(std::size_t index);
std::optional<NodeKind> findKind(std::string_view name);
std::span<const std::string_view> fieldsOf(NodeKind kind);

// Exact dispatch also works for inherited nodes such as ForStmt and WhileStmt.
// A visitor can overload operator() and provide a common IRNode fallback.
template<class Visitor>
decltype(auto) visit(const IRNode& node, Visitor&& visitor) {
    switch (kindOf(node)) {
#define ELITE_IR_NODE(T, ...) case NodeKind::T: return visitor(static_cast<const T&>(node));
#include "Nodes.def"
#undef ELITE_IR_NODE
    }
    throw std::invalid_argument("Unknown IR node kind");
}

template<class Visitor>
const IRNode& rewriteTyped(IRContext& ctx, const IRNode& root, Visitor&& visitor) {
    return rewrite(ctx, root, [&](const IRNode& node) -> const IRNode& {
        return visit(node, visitor);
    });
}

// Same field list for immutable reconstruction and structural dumps.
template<class Consumer>
decltype(auto) describe(const IRNode& node, Consumer&& consume) {
    switch (kindOf(node)) {
#define ELITE_IR_NODE(T, ...) case NodeKind::T: { \
    const auto& x = static_cast<const T&>(node); \
    return consume(x, __VA_ARGS__); \
}
#include "Nodes.def"
#undef ELITE_IR_NODE
    }
    throw std::invalid_argument("Unknown IR node kind");
}

// Passes with analyses keyed by the input graph need both identities.
using RewriteWithOriginal = std::function<const IRNode&(const IRNode&, const IRNode&)>;
const IRNode& rewriteWithOriginal(IRContext&, const IRNode&, const RewriteWithOriginal&);
std::string print(const IRNode&);
// One shared numbering space for definitions and uses across imported modules.
std::string printModules(std::span<const Module* const> modules);
}
