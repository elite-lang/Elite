#pragma once
#include "ComptimeValue.h"
#include <algorithm>
#include <set>

namespace Elite::Translater::CT {
// Domains own their operands, never a generator's stack frame. Concrete
// types retain their interned IR identity until lifted into an expression.
struct TypeDomain {
    std::string op;
    const IR::Type* exact = nullptr;
    Domain left, right;
    unsigned depth = 1;

    static bool builtin(const std::string& name) {
        static const std::set<std::string> names{
            "Any", "Never", "Numeric", "Integer", "Signed", "Unsigned", "Floating"};
        return names.contains(name);
    }

    static Domain operand(const Value& value) {
        if (auto d = std::get_if<Domain>(&value)) return *d;
        if (auto t = std::get_if<const IR::Type*>(&value))
            return std::make_shared<TypeDomain>("exact", *t);
        throw std::invalid_argument("Expected a compile-time Type operand");
    }

    static Domain combine(std::string op, Domain a, Domain b = {}) {
        auto depth = 1 + std::max(a->depth, b ? b->depth : 0u);
        if (depth > 256) throw std::invalid_argument("Type domain nesting limit");
        return std::make_shared<TypeDomain>(std::move(op), nullptr, a, b, depth);
    }

    bool contains(const IR::Type& type, size_t& budget) const {
        return matches(&type, budget);
    }

    // Every non-numeric identity absent from the expression has the same
    // membership. nullptr represents that residual class, never a real type.
    bool matches(const IR::Type* type, size_t& budget) const {
        if (!budget) throw std::invalid_argument("Type domain evaluation limit");
        --budget;
        if (exact) return exact == type;
        if (op == "~") return !left->matches(type, budget);
        if (op == "&") return left->matches(type, budget) && right->matches(type, budget);
        if (op == "|") return left->matches(type, budget) || right->matches(type, budget);
        if (op == "-") return left->matches(type, budget) && !right->matches(type, budget);
        if (op == "Any") return true;
        auto integer = dynamic_cast<const IR::IntegerType*>(type);
        auto floating = dynamic_cast<const IR::FloatType*>(type);
        if (op == "Numeric") return integer || floating;
        if (op == "Integer") return integer;
        if (op == "Floating") return floating;
        if (op == "Signed") return integer && integer->isSigned;
        if (op == "Unsigned") return integer && !integer->isSigned;
        return false;
    }

    bool empty(IR::TypeContext& types) const {
        std::set<const IR::Type*> samples{nullptr};
        for (unsigned bits : {8, 16, 32, 64}) {
            samples.insert(&types.integer(bits));
            samples.insert(&types.integer(bits, false));
        }
        for (unsigned bits : {32, 64}) samples.insert(&types.floating(bits));
        std::set<const TypeDomain*> visited;
        auto collect = [&](auto& self, const TypeDomain* node) -> void {
            if (!node || !visited.insert(node).second) return;
            if (node->exact) samples.insert(node->exact);
            self(self, node->left.get());
            self(self, node->right.get());
        };
        collect(collect, this);
        size_t budget = 100000;
        for (auto sample : samples)
            if (matches(sample, budget)) return false;
        return true;
    }

};

inline bool typeValue(const Value& v) {
    return std::holds_alternative<Domain>(v) || std::holds_alternative<const IR::Type*>(v);
}
}
