#include "Expand.h"
#include "AST/Print.h"
#include <algorithm>
#include <map>
#include <set>

namespace Elite::OO {
namespace {
namespace A = AST;
using Methods = std::map<std::string, A::FunctionDecl>;
struct Layout {
    std::string name, parent;
    bool contract;
    std::vector<A::VarDecl> fields;
    Methods methods;
    std::set<std::string> views;
};

bool sameSignature(A::FunctionDecl a, A::FunctionDecl b) {
    auto x = a.parameters(), y = b.parameters();
    if (x.size() != y.size() || A::print(*a.result().node()) != A::print(*b.result().node())) return false;
    for (size_t i = 0; i < x.size(); ++i)
        if (A::print(*x[i].type().node()) != A::print(*y[i].type().node())) return false;
    return true;
}

class Expansion {
    const A::Registry& r;
    std::map<std::string, A::Decl> sources;
    std::map<std::string, Layout> ready;
    std::set<std::string> active;
    std::vector<A::Decl> output;

    const Layout& resolve(const std::string& name) {
        if (ready.contains(name)) return ready.at(name);
        if (!sources.contains(name)) throw std::invalid_argument("Unknown OO type: " + name);
        if (!active.insert(name).second) throw std::invalid_argument("Inheritance cycle: " + name);
        auto decl = sources.at(name);
        Layout t{name, {}, decl.is<A::OOInterfaceDecl>(), {}, {}, {}};
        if (!t.contract) {
            auto c = decl.as<A::OOClassDecl>();
            if (c.parent()) {
                auto& base = resolve(c.parent().value().name());
                if (base.contract) throw std::invalid_argument("Expected base class: " + base.name);
                t.parent = base.name;
                t.fields = base.fields;
                t.methods = base.methods;
                t.views = base.views;
                t.views.insert(base.name);
            }
            std::set<std::string> listed;
            for (auto id : c.contracts()) {
                if (!listed.insert(id.name()).second) throw std::invalid_argument("Duplicate interface: " + id.name());
                if (!resolve(id.name()).contract) throw std::invalid_argument("Expected interface: " + id.name());
                t.views.insert(id.name());
            }
        }
        auto body = t.contract ? decl.as<A::OOInterfaceDecl>().body() : decl.as<A::OOClassDecl>().body();
        std::set<std::string> seen;
        for (auto field : t.fields) seen.insert(field.name().name());
        for (auto member : body.statements()) {
            if (!t.contract && member.is<A::VarDecl>()) {
                auto f = member.as<A::VarDecl>();
                auto key = f.name().name();
                if (!f.type() || key == "self" || key == "super" || !seen.insert(key).second || t.methods.contains(key))
                    throw std::invalid_argument("Invalid or duplicate field: " + name + "." + key);
                t.fields.push_back(f);
                continue;
            }
            if (!member.is<A::FunctionDecl>()) throw std::invalid_argument("Expected method in " + name);
            auto f = member.as<A::FunctionDecl>();
            auto key = f.name().name(), label = name + "." + key;
            if (!seen.insert(key).second) throw std::invalid_argument("Duplicate member: " + label);
            if (bool(f.body()) == t.contract) throw std::invalid_argument("Invalid method body: " + label);
            for (auto p : f.parameters())
                if (p.defaultValue() || p.name().name() == "self" || p.name().name() == "super")
                    throw std::invalid_argument("Invalid method parameter: " + label);
            auto mods = f.modifiers();
            bool marked = mods.size() == 1 && mods.front().name() == "override";
            if (!mods.empty() && !marked) throw std::invalid_argument("Unsupported method modifier: " + label);
            auto old = t.methods.find(key);
            if (marked && old == t.methods.end()) throw std::invalid_argument("Nothing to override: " + label);
            if (old != t.methods.end()) {
                if (!marked) throw std::invalid_argument("Missing @override: " + label);
                if (!sameSignature(old->second, f)) throw std::invalid_argument("Override signature mismatch: " + label);
            }
            t.methods.insert_or_assign(key, f);
        }
        for (auto& view : t.views) {
            auto& base = ready.at(view);
            if (!base.contract) continue;
            for (auto& [key, required] : base.methods) {
                auto label = name + " implements " + view + "." + key;
                if (!t.methods.contains(key)) throw std::invalid_argument("Missing method: " + label);
                if (!sameSignature(t.methods.at(key), required))
                    throw std::invalid_argument("Interface signature mismatch: " + label);
            }
        }
        active.erase(name);
        return ready.emplace(name, std::move(t)).first->second;
    }

    A::Identifier id(std::string s) { return A::Identifier(r, s); }
    A::NamedType type(std::string s) { return A::NamedType(r, s); }
    A::CallExpr call(std::string name, std::vector<A::Expr> args) {
        return A::CallExpr(r, id(name), args);
    }
    void function(std::string name, A::TypeExpr result, std::vector<A::Parameter> params,
                  A::Block body, bool visible = false) {
        output.emplace_back(A::FunctionDecl(r, id(name), result, params, body,
            {id(visible ? "public" : "private")}));
    }
    void record(std::string name, std::vector<A::Stmt> fields) {
        output.emplace_back(A::StructDecl(r, id(name), A::Block(r, fields)));
    }
    // Specialize inherited bodies for the concrete state layout. Virtual calls
    // use the leaf implementation, super starts at the lexical parent's table.
    std::string impl(const Layout& leaf, const Layout& start, const std::string& key) {
        auto owner = &start;
        while (!owner->parent.empty()) {
            auto& parent = ready.at(owner->parent);
            if (!parent.methods.contains(key) || parent.methods.at(key).node() != owner->methods.at(key).node()) break;
            owner = &parent;
        }
        return "$impl$" + leaf.name + "$" + owner->name + "$" + key;
    }

    A::NodeRef rewrite(A::NodeRef n, const Layout& leaf, const Layout& owner) {
        auto& schema = n->schema();
        // self is a borrowed state pointer, never an ordinary value that
        // source code may delete, rebind, or return.
        if (schema.kind == A::Identifier::kindName()) {
            auto name = A::Identifier(n).name();
            if (name == "self" || name == "super")
                throw std::invalid_argument("Expected member access on " + name);
        }
        for (auto& field : schema.fields) {
            if (field.type != A::Type::Child) continue;
            if (schema.kind == A::MemberExpr::kindName() && field.name == "object") {
                auto base = A::MemberExpr(n).object();
                if (base.is<A::Identifier>()) {
                    auto key = base.as<A::Identifier>().name();
                    if (key == "self" || key == "super") continue;
                }
            }
            auto slot = n->get(field.name);
            bool changed = false;
            for (auto& item : slot) {
                auto child = rewrite(item.asChild(), leaf, owner);
                if (child != item.asChild()) { item = A::Value(child); changed = true; }
            }
            if (changed) n = r.replace(*n, field.name, std::move(slot));
        }
        if (schema.kind != A::CallExpr::kindName()) return n;
        auto c = A::CallExpr(n);
        if (!c.callee().is<A::MemberExpr>()) return n;
        auto m = c.callee().as<A::MemberExpr>();
        if (!m.object().is<A::Identifier>()) return n;
        auto target = m.object().as<A::Identifier>().name();
        if (target != "self" && target != "super") return n;
        if (target == "super" && owner.parent.empty()) throw std::invalid_argument("No superclass: " + owner.name);
        auto& start = target == "super" ? ready.at(owner.parent) : leaf;
        auto key = m.member().name();
        if (!start.methods.contains(key)) throw std::invalid_argument("Unknown method: " + start.name + "." + key);
        auto args = c.arguments();
        args.insert(args.begin(), id("self"));
        return call(impl(leaf, start, key), args).node();
    }

    void emit(const Layout& t) {
        std::vector<A::Stmt> slots{A::VarDecl(r, id("$owner"), type("library.oo.views.OOOwner"), {})};
        for (auto& [key, f] : t.methods) {
            std::vector<A::TypeExpr> signature;
            for (auto p : f.parameters()) signature.push_back(p.type());
            signature.push_back(f.result());
            slots.push_back(A::VarDecl(r, id("$method$" + key), A::ApplyType(r, "Fn", signature), {}));
        }
        record(t.name, slots);
        if (t.contract) return;

        auto state = type("$state$" + t.name);
        auto pointer = A::PointerType(r, state);
        record(state.name(), {t.fields.begin(), t.fields.end()});
        auto self = id("self");
        auto receiver = A::Parameter(r, {}, self, pointer, {});
        for (auto owner = &t; owner; owner = owner->parent.empty() ? nullptr : &ready.at(owner->parent)) {
            for (auto& [key, f] : owner->methods) {
                if (!owner->parent.empty()) {
                    auto& inherited = ready.at(owner->parent).methods;
                    if (inherited.contains(key) && inherited.at(key).node() == f.node()) continue;
                }
                auto params = f.parameters();
                params.insert(params.begin(), receiver);
                function(impl(t, *owner, key), f.result(), params,
                         A::Block(rewrite(f.body().value().node(), t, *owner)));
            }
        }
        auto destroy = "$destroy$" + t.name;
        function(destroy, type("Void"), {receiver}, A::Block(r, {A::DeleteStmt(r, self)}));
        std::vector<A::Parameter> params;
        std::vector<A::Expr> values;
        for (auto field : t.fields) {
            params.emplace_back(r, std::vector<A::Identifier>{}, field.name(), field.type().value(), field.initializer());
            values.push_back(field.name());
        }
        auto local = id("$instance");
        auto init = A::VarDecl(r, local, pointer, A::NewExpr(r, state, values, {}));
        auto runtime = A::MemberExpr(r, A::MemberExpr(r, id("library"), id("oo")), id("views"));
        auto own = A::MemberExpr(r, runtime, id("ooOwner"));
        std::vector<A::Expr> bound{A::CallExpr(r, own, {A::LambdaExpr(r, {}, call(destroy, {local}))})};
        for (auto& [key, f] : t.methods) {
            std::vector<A::Expr> args{local};
            for (auto p : f.parameters()) args.push_back(p.name());
            bound.push_back(A::LambdaExpr(r, f.parameters(), call(impl(t, t, key), args)));
        }
        function(t.name, type(t.name), params, A::Block(r, {init, A::ReturnStmt(r, call("$view$" + t.name, bound))}), true);
        for (auto& view : t.views) {
            std::vector<A::Expr> fields{A::MemberExpr(r, self, id("$owner"))};
            for (auto& [key, _] : ready.at(view).methods)
                fields.push_back(A::MemberExpr(r, self, id("$method$" + key)));
            function(projection(t.name, view), type(view), {A::Parameter(r, {}, self, type(t.name), {})},
                     A::Block(r, {A::ReturnStmt(r, call("$view$" + view, fields))}));
        }
    }
public:
    explicit Expansion(const A::Registry& registry) : r(registry) {}
    A::NodeRef run(A::Program program) {
        auto items = program.statements();
        for (auto d : items) {
            if (!d.is<A::OOClassDecl>() && !d.is<A::OOInterfaceDecl>()) continue;
            auto name = A::Identifier(d.node()->one("name").asChild()).name();
            if (!sources.emplace(name, A::Decl(d.node())).second) throw std::invalid_argument("Duplicate OO type: " + name);
        }
        if (sources.empty()) return program.node();
        for (auto& [name, _] : sources) resolve(name);
        for (auto& [_, t] : ready) emit(t);
        std::erase_if(items, [](A::Stmt d) { return d.is<A::OOClassDecl>() || d.is<A::OOInterfaceDecl>(); });
        items.insert(items.end(), output.begin(), output.end());
        return program.withStatements(r, items).node();
    }
};
}
AST::NodeRef expand(const AST::Registry& r, AST::Program program) {
    return Expansion(r).run(program);
}
}
