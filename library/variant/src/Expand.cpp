#include "Expand.h"
#include <map>

namespace Elite::Variant {
namespace {
using namespace AST;

// Generated names contain '$', which cannot occur in a source identifier.
class Expansion {
    const Registry& r;
    std::map<std::string, std::map<std::string, VariantCase>> cases;
    unsigned serial = 0;

    Identifier id(const std::string& name) const { return Identifier(r, name); }
    NamedType type(const std::string& name) const { return NamedType(r, name); }
    MemberExpr field(Expr base, const std::string& name) const { return MemberExpr(r, base, id(name)); }
    VarDecl slot(const std::string& name, TypeExpr t) const { return VarDecl(r, id(name), t, {}); }

    void emit(VariantDecl decl, std::vector<Stmt>& out) {
        auto name = decl.name().name();
        if (cases.contains(name)) throw std::invalid_argument("Duplicate variant: " + name);
        auto& alternatives = cases[name];
        auto tag = name + "$Tag", storage = name + "$Payload";
        std::vector<EnumCase> tags;
        std::vector<Stmt> payload;
        for (auto item : decl.cases()) {
            auto key = item.name().name();
            if (!alternatives.emplace(key, item).second)
                throw std::invalid_argument("Duplicate variant case: " + key);
            tags.emplace_back(r, item.name(), OptionalChild<Expr>{});
            auto row = storage + "$" + key;
            std::vector<Stmt> fields;
            std::vector<Expr> args;
            for (auto p : item.parameters()) {
                if (!p.modifiers().empty()) throw std::invalid_argument("Unexpected variant field annotation");
                fields.push_back(slot(p.name().name(), p.type()));
                args.push_back(p.name());
            }
            out.push_back(StructDecl(r, id(row), Block(r, fields)));
            payload.push_back(slot(key, type(row)));
            auto init = NamedArg(r, key, CallExpr(r, id(row), args));
            auto data = CallExpr(r, id(storage), {init});
            auto value = CallExpr(r, id(name), {field(id(tag), key), data});
            auto body = Block(r, {ReturnStmt(r, value)});
            out.push_back(FunctionDecl(r, id(name + "$make$" + key), type(name), item.parameters(), body, {id("private")}));
        }
        auto base = tags.size() <= 256 ? "UInt8" : tags.size() <= 65536 ? "UInt16" : "UInt32";
        out.push_back(EnumDecl(r, id(tag), type(base), tags));
        out.push_back(UnionDecl(r, id(storage), Block(r, payload)));
        out.push_back(StructDecl(r, id(name), Block(r, {slot("$tag", type(tag)), slot("$data", type(storage))})));
    }

    std::pair<std::string, std::string> alternative(Expr e) const {
        if (!e.is<MemberExpr>()) return {};
        auto m = e.as<MemberExpr>();
        if (!m.object().is<Identifier>()) return {};
        auto name = m.object().as<Identifier>().name();
        if (!cases.contains(name)) return {};
        auto key = m.member().name();
        if (!cases.at(name).contains(key)) throw std::invalid_argument("Unknown variant case: " + name + "." + key);
        return {name, key};
    }

    // Bind the subject once. Payload reads occur only in the corresponding
    // tag arm, leaving exhaustiveness and duplicate checks to enum matching.
    template<class Match>
    NodeRef match(Match m) {
        auto temp = id("$subject" + std::to_string(serial++));
        auto arms = m.arms();
        std::string owner;
        for (auto& arm : arms) {
            auto p = arm.pattern();
            bool call = p.template is<CallExpr>();
            auto [name, key] = alternative(call ? p.template as<CallExpr>().callee() : p);
            if (name.empty()) continue;
            if (!owner.empty() && owner != name) throw std::invalid_argument("Mixed variant patterns");
            owner = name;
            auto params = cases.at(name).at(key).parameters();
            auto args = call ? p.template as<CallExpr>().arguments() : std::vector<Expr>{};
            if (args.size() != params.size()) throw std::invalid_argument("Wrong variant pattern arity: " + key);
            std::vector<Stmt> bindings;
            for (size_t i = 0; i < args.size(); ++i) {
                if (!args[i].template is<Identifier>()) throw std::invalid_argument("Expected variant binding");
                auto local = args[i].template as<Identifier>();
                if (local.name() == "_") continue;
                auto value = field(field(field(temp, "$data"), key), params[i].name().name());
                bindings.push_back(VarDecl(r, local, {}, value));
            }
            auto tag = field(id(name + "$Tag"), key);
            if constexpr (std::is_same_v<Match, MatchExpr>)
                arm = MatchArm(r, tag, BlockExpr(r, Block(r, bindings), arm.result()));
            else {
                auto body = arm.body().statements();
                bindings.insert(bindings.end(), body.begin(), body.end());
                arm = MatchStmtArm(r, tag, Block(r, bindings));
            }
        }
        if (owner.empty()) return m.node();
        auto init = VarDecl(r, temp, type(owner), m.subject());
        auto dispatch = Match(r, field(temp, "$tag"), arms);
        if constexpr (std::is_same_v<Match, MatchExpr>)
            return BlockExpr(r, Block(r, {init}), dispatch).node();
        else return Block(r, {init, dispatch}).node();
    }

    NodeRef rewrite(NodeRef node, bool inFunction = false) {
        Syntax s(node);
        if (inFunction && s.is<VarDecl>()) {
            auto local = s.as<VarDecl>();
            if (!local.initializer() && local.type() && local.type().value().is<NamedType>() &&
                cases.contains(local.type().value().as<NamedType>().name()))
                throw std::invalid_argument("Variant requires an initializer: " + local.name().name());
        }
        if (s.is<MatchExpr>()) node = match(s.as<MatchExpr>());
        if (s.is<MatchStmt>()) node = match(s.as<MatchStmt>());
        if (s.is<CallExpr>()) {
            auto call = s.as<CallExpr>();
            auto [name, key] = alternative(call.callee());
            if (!name.empty()) node = call.withCallee(r, id(name + "$make$" + key)).node();
        } else if (s.is<MemberExpr>()) {
            auto [name, key] = alternative(s.as<MemberExpr>());
            if (!name.empty()) node = CallExpr(r, id(name + "$make$" + key), {}).node();
        }
        for (auto& f : node->schema().fields) {
            if (f.type != Type::Child) continue;
            auto values = node->get(f.name);
            bool changed = false;
            for (auto& item : values) {
                auto next = rewrite(item.asChild(), inFunction || s.is<FunctionDecl>());
                if (next != item.asChild()) { item = Value(next); changed = true; }
            }
            if (changed) node = r.replace(*node, f.name, std::move(values));
        }
        return node;
    }
public:
    explicit Expansion(const Registry& registry) : r(registry) {}
    NodeRef run(Program program) {
        std::vector<Stmt> out;
        for (auto stmt : program.statements())
            if (stmt.is<VariantDecl>()) emit(stmt.as<VariantDecl>(), out);
        for (auto stmt : program.statements())
            if (!stmt.is<VariantDecl>()) out.emplace_back(rewrite(stmt.node()));
        return program.withStatements(r, out).node();
    }
};
}
AST::NodeRef expand(const AST::Registry& r, AST::Program program) {
    return Expansion(r).run(program);
}
}
