#pragma once
#include "Comptime.h"
#include "Diagnostic.h"
#include <set>

namespace Elite::Translater {

// Positive handles denote source nodes. A negative handle denotes a builder
// result local to one visit. The caller cannot forge a reference to a sibling.
struct SemanticContext {
    using Node = AST::NodeRef;
    using Id = std::int64_t;
    std::map<Node, Id> ids;
    std::vector<Node> nodes{nullptr};
    std::map<Node, Node> parent, binding;
    std::map<Node, const IR::Type*> types;
    std::map<Node, const IR::ValueExpr*> values;
    std::map<const IR::Symbol*, Node> declarations;
    std::map<Node, std::string> files;
    std::map<Node, std::vector<Node>> imports;
    std::map<Node, Node> typeDecl;

    Id index(Node node, Node owner = {}) {
        if (!node) return 0;
        auto [it, fresh] = ids.emplace(node, nodes.size());
        if (!fresh) return it->second;
        nodes.push_back(node);
        if (owner) parent.emplace(node, owner);
        for (auto& field : node->schema().fields)
            if (field.type == AST::Type::Child)
                for (auto& v : node->get(field.name)) index(v.asChild(), node);
        return it->second;
    }

    static std::string kind(Node n) {
        auto& name = n->schema().kind;
        return name.starts_with("Elite.") ? name.substr(6) : name;
    }
    std::string type(Node n) const {
        auto it = types.find(n);
        if (it == types.end()) return {};
        auto name = diagnosticType(*it->second);
        return name == "Float64" ? "Float" : name;
    }
    static const AST::Value* field(Node n, const std::string& key, Id at = 0) {
        for (auto& f : n->schema().fields) {
            if (f.name != key) continue;
            auto& slot = n->get(key);
            if (at >= 0 && size_t(at) < slot.size()) return &slot[at];
        }
        return nullptr;
    }
    Node enclosing(Node n, const std::string& key) const {
        while (n && parent.contains(n)) {
            if (key == "function" && kind(n) == "FunctionDecl") return n;
            if (key == "scope" && kind(n) == "Block") return n;
            n = parent.at(n);
        }
        return n;
    }
    CT::Value query(const std::string& method, const std::vector<CT::Value>& args) {
        auto id = std::get<Id>(args.at(0));
        auto& key = std::get<std::string>(args.at(1));
        if (id <= 0 || size_t(id) >= nodes.size()) throw std::invalid_argument("Invalid semantic node");
        auto n = nodes[id];
        if (method == "semanticText") {
            if (key == "kind") return kind(n);
            if (key == "type") return type(n);
            if (key == "file") return files[enclosing(n, "root")];
            auto v = field(n, key);
            if (key == "name" && v && v->type() == AST::Type::Child) v = field(v->asChild(), key);
            return v && v->type() == AST::Type::Text ? v->asText() : std::string{};
        }
        auto at = std::get<Id>(args.at(2));
        if (key == "importCount" || key == "import") {
            auto& items = imports[enclosing(n, "root")];
            if (key == "importCount") return Id(items.size());
            return at >= 0 && size_t(at) < items.size() ? index(items[at]) : Id(0);
        }
        if (key == "typeDecl") return index(typeDecl[n]);
        if (key == "begin") return Id(n->source.begin);
        if (key == "end") return Id(n->source.end);
        if (key == "parent") return parent.contains(n) ? index(parent.at(n)) : Id(0);
        if (key == "binding") return index(binding[n]);
        if (key == "root" || key == "function" || key == "scope") return index(enclosing(n, key));
        if (key == "count" || key == "child") {
            Id count = 0;
            for (auto& f : n->schema().fields)
                if (f.type == AST::Type::Child)
                    for (auto& v : n->get(f.name)) {
                        if (key == "child" && count == at) return index(v.asChild());
                        ++count;
                    }
            return key == "count" ? count : Id(0);
        }
        auto v = field(n, key, at);
        if (v && v->type() == AST::Type::Child) return index(v->asChild());
        if (v && v->type() == AST::Type::Integer) return v->asInteger();
        return Id(0);
    }
};

struct SemanticBuilder {
    using Id = SemanticContext::Id;
    struct Op { std::string name; Id x, y; int uses; };
    Id current;
    std::string type;
    std::vector<Op> ops;
    Id left = 0, right = 0;
    // Bound the expanded tree, including constant-only shared subexpressions.
    std::vector<unsigned> sizes;
    unsigned size(Id id) const { return id > 0 ? 1 : sizes.at(-id - 1); }
    int uses(Id id) const {
        if (id == current) return 1;
        if (id >= 0 || id < -Id(ops.size())) throw std::invalid_argument("Invalid semantic IR handle");
        return ops[-id - 1].uses;
    }
    Id build(const std::vector<CT::Value>& args) {
        auto name = std::get<std::string>(args.at(0));
        auto x = std::get<Id>(args.at(1)), y = std::get<Id>(args.at(2));
        if (ops.size() >= 64) throw std::invalid_argument("Semantic IR builder limit");
        int count = 0;
        unsigned cost = 1;
        if (name == "Int" || name == "Bool") {
            if (name != type || (name == "Bool" && x != 0 && x != 1))
                throw std::invalid_argument("Semantic IR type mismatch");
        } else {
            if (type != "Int" || name.size() != 1 || std::string("+-*&|^").find(name) == std::string::npos)
                throw std::invalid_argument("Unsupported semantic IR operation");
            if (left && x == left && y == right) count = 1;
            else count = uses(x) + uses(y);
            cost += size(x) + size(y);
            if (cost > 256) throw std::invalid_argument("Semantic IR builder limit");
            if (count > 1) throw std::invalid_argument("Duplicated semantic IR input");
        }
        sizes.push_back(cost);
        ops.push_back({name, x, y, count});
        return -Id(ops.size());
    }
    const IR::ValueExpr& emit(IR::IRContext& ctx, const IR::ValueExpr& input, Id result) const {
        IR::IRBuilder b(ctx, input.origin);
        IR::Values built;
        auto get = [&](Id id) -> const IR::ValueExpr& {
            if (id == current) return input;
            if (id < 0) return *built.at(-id - 1);
            auto& binary = dynamic_cast<const IR::BinaryExpr&>(input);
            return id == left ? binary.left : binary.right;
        };
        for (auto& op : ops) {
            if (op.name == "Int") built.push_back(&b.integer(b.types.integer(32), op.x));
            else if (op.name == "Bool") built.push_back(&ctx.create<IR::BoolConstant>(input.origin, input.type, op.x != 0));
            else {
                using B = IR::BinaryOp;
                static const std::map<std::string, B> binary{{"+", B::Add}, {"-", B::Subtract}, {"*", B::Multiply},
                    {"&", B::BitAnd}, {"|", B::BitOr}, {"^", B::BitXor}};
                built.push_back(&b.binary(binary.at(op.name), get(op.x), get(op.y)));
            }
        }
        return get(result);
    }
};
}
