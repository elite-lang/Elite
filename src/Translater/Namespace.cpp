#include "Namespace.h"
#include "Overload.h"
#include <algorithm>
#include <optional>
#include <set>

namespace Elite::Translater {
namespace {
namespace A = AST;
using Binding = NamespaceIndex::Binding;
using Table = NamespaceIndex::Table;
using Access = Visibility;

std::string join(const std::string& prefix, const std::string& name) {
    return prefix.empty() ? name : prefix + "." + name;
}

std::string parent(const std::string& path) {
    auto dot = path.rfind('.');
    return dot == std::string::npos ? "" : path.substr(0, dot);
}

Access access(const std::string& tag) {
    if (tag == "private") return Access::Private;
    if (tag == "internal") return Access::Internal;
    if (tag == "public") return Access::Public;
    throw std::invalid_argument("Invalid visibility: @" + tag);
}

std::optional<std::string> pathOf(A::Syntax expr) {
    if (expr.is<A::Identifier>()) return expr.as<A::Identifier>().name();
    if (expr.is<A::MemberExpr>()) {
        auto m = expr.as<A::MemberExpr>();
        if (auto base = pathOf(m.object())) return join(*base, m.member().name());
    }
    return {};
}

struct Scope {
    std::string path;
    std::map<std::string, std::string> locals;
    const Table* localImports = nullptr;
    bool quoted = false;
};

// Leave ordinary modules and extension nodes in their original registry.
bool needsBinding(A::Syntax node) {
    if (node.is<A::NamespaceDecl>() || node.is<A::VisibleDecl>() || node.is<A::ImportDecl>()) return true;
    if (node.is<A::FunctionDecl>() && std::ranges::any_of(node.as<A::FunctionDecl>().modifiers(),
            [](auto tag) { return tag.name() == "internal"; })) return true;
    for (auto& field : node.node()->schema().fields) {
        if (field.type != A::Type::Child) continue;
        for (auto& v : node.node()->get(field.name))
            if (needsBinding(A::Syntax(v.asChild()))) return true;
    }
    return false;
}

struct Binder {
    NamespaceIndex& index;
    IR::IRContext& context;
    const IR::ModuleSymbol* module;
    std::map<std::string, const IR::NamespaceSymbol*> symbols;
    A::Registry registry;
    Table names;
    std::map<std::string, Access> spaces;
    struct Entry { A::Decl decl; std::string scope, key; IR::SymbolScope lexical{}; };
    std::vector<Entry> entries;
    size_t serial = 0;

    Binder(NamespaceIndex& target, IR::IRContext& ctx, const IR::ModuleSymbol* mod)
        : index(target), context(ctx), module(mod) { A::registerEliteNodes(registry); }

    A::NodeRef replace(A::NodeRef node, const std::string& field, A::Slot slot) {
        return registry.replace(*node, field, std::move(slot));
    }

    A::NodeRef id(A::NodeRef old, const std::string& key) {
        return registry.make(A::Identifier::kindName(), {{A::Value(key)}}, old->source);
    }

    void collect(A::Decl decl, std::string path, Access outer, std::string boundary, bool anonymous = false) {
        std::optional<Access> modifier;
        if (decl.is<A::VisibleDecl>()) {
            auto wrapper = decl.as<A::VisibleDecl>();
            modifier = access(wrapper.modifier().name());
            decl = wrapper.declaration();
        }
        if (decl.is<A::FunctionDecl>()) {
            auto mods = decl.as<A::FunctionDecl>().modifiers();
            for (auto tag : mods) {
                if (tag.name() != "internal" && tag.name() != "private" && tag.name() != "public") continue;
                if (modifier) throw std::invalid_argument("Conflicting visibility modifiers");
                modifier = access(tag.name());
            }
            if (modifier == Access::Internal) {
                std::erase_if(mods, [](auto tag) { return tag.name() == "internal"; });
                decl = A::Decl(replace(decl.node(), "modifiers", A::detail::pack(mods)));
            }
        }
        auto owner = anonymous && modifier == Access::Public ? parent(path) : path;
        auto level = std::min(outer, modifier.value_or(Access::Public));
        if (modifier == Access::Private) boundary = path;
        if (decl.is<A::NamespaceDecl>()) {
            auto space = decl.as<A::NamespaceDecl>();
            auto label = space.name();
            if (!label && modifier) throw std::invalid_argument("Anonymous namespace cannot have visibility");
            auto id = label ? label.value().name() : "$anon" + std::to_string(serial++);
            bool instance = id.starts_with("$instance$");
            if (instance) id.erase(0, 10);
            auto child = join(path, id);
            if (names.contains(child) || (spaces.contains(child) && spaces.at(child) != level))
                throw std::invalid_argument("Conflicting namespace: " + child);
            spaces[child] = level;
            if (!symbols.contains(child)) {
                auto* enclosing = path.empty() ? nullptr : symbols.at(path);
                const IR::Symbol* container = enclosing ? static_cast<const IR::Symbol*>(enclosing) : module;
                IR::Origin origin;
                origin.line = decl.node()->source.line;
                origin.column = decl.node()->source.column;
                symbols[child] = &context.create<IR::NamespaceSymbol>(origin,
                    label ? id : "", container, IR::SymbolScope{enclosing, level});
            }
            for (auto stmt : space.body().statements())
                collect(A::Decl(stmt.node()), child, level, boundary, !label);
            // Expansion has already renamed Self to the instance identifier.
            if (instance) {
                auto key = join(child, id);
                if (auto it = names.find(key); it != names.end()) {
                    names.emplace(child, it->second);
                    if (index.exports.contains(key)) index.exports[child] = it->second;
                }
            }
            return;
        }
        if (!(decl.is<A::FunctionDecl>() || decl.is<A::StructDecl>() || decl.is<A::EnumDecl>() ||
              decl.is<A::MacroDecl>() || decl.is<A::ConstDecl>() || decl.is<A::VarDecl>())) {
            if (!path.empty()) throw std::invalid_argument("Unsupported namespace declaration: " + decl.kind());
            entries.push_back({decl, {}, {}});
            return;
        }
        auto name = A::Identifier(decl.node()->one("name").asChild()).name();
        auto full = join(owner, name);
        if (spaces.contains(full)) throw std::invalid_argument("Conflicting namespace: " + full);
        if (anonymous && modifier != Access::Public) {
            level = Access::Private;
            boundary = path;
        }
        // Keep native function names (including private externs) intact.
        bool native = path.empty() && decl.is<A::FunctionDecl>() && modifier != Access::Internal;
        std::string key = full;
        if (!native && (!owner.empty() || level != Access::Public || (modifier && (decl.is<A::ConstDecl>() || decl.is<A::VarDecl>())))) {
            std::replace(key.begin(), key.end(), '.', '$');
            key = (level == Access::Private ? "$private$" :
                   level == Access::Internal ? "$internal$" : "$ns$") + encodeName(module->name) + "$" + key;
        }
        if (!native && level != Access::Public) index.restricted.emplace(key, level);
        Binding binding{key, level, boundary, decl.is<A::ConstDecl>() || decl.is<A::VarDecl>()};
        if (auto [it, added] = names.emplace(full, binding); !added && it->second.key != key)
            throw std::invalid_argument("Conflicting visibility: " + full);
        if (level != Access::Private && (key != full || (binding.constant && modifier)))
            index.exports[full] = binding;
        entries.push_back({decl, path, key, {owner.empty() ? nullptr : symbols.at(owner), level}});
    }

    std::string resolve(const Scope& scope, const std::string& name) const {
        auto root = name.substr(0, name.find('.'));
        if (auto it = scope.locals.find(root); it != scope.locals.end())
            return name == root ? it->second : name;
        for (auto path = scope.path;; path = parent(path)) {
            auto full = join(path, name);
            if (auto it = names.find(full); it != names.end()) {
                auto& b = it->second;
                if (!b.owner.empty() && b.owner != scope.path && !scope.path.starts_with(b.owner + "."))
                    throw std::invalid_argument("Private declaration: " + full);
                return b.key;
            }
            auto& imports = scope.localImports ? *scope.localImports : index.imports;
            if (auto it = imports.find(full); it != imports.end()) {
                if (it->second.key.empty()) throw std::invalid_argument("Ambiguous declaration: " + full);
                return it->second.key;
            }
            if (path.empty()) break;
        }
        return name;
    }

    // The parser owns the original registry. Rebuild changed trees in a
    // single registry, preserving source ranges and DSL field layouts.
    A::NodeRef copy(A::NodeRef n) {
        A::Fields fields;
        for (auto& f : n->schema().fields) {
            auto slot = n->get(f.name);
            if (f.type == A::Type::Child)
                for (auto& v : slot) v = A::Value(copy(v.asChild()));
            fields.push_back(std::move(slot));
        }
        if (!registry.contains(n->schema().kind)) {
            for (auto& c : n->schema().categories)
                if (!registry.hasCategory(c)) registry.category(c);
            registry.define(n->schema());
        }
        return registry.make(n->schema().kind, std::move(fields), n->source);
    }

    A::NodeRef rename(A::NodeRef n, const std::string& key) {
        return replace(n, "name", {A::Value(id(n->one("name").asChild(), key))});
    }

    A::NodeRef rewrite(A::Syntax node, Scope scope) {
        // An import in quoted syntax is data until the fragment is expanded.
        if (node.is<A::QuoteExpr>()) scope.quoted = true;
        auto n = node.node();
        if (node.is<A::Identifier>() || node.is<A::MemberExpr>()) {
            if (auto path = pathOf(node)) {
                auto key = resolve(scope, *path);
                if (key != *path) return id(n, key);
            }
            if (node.is<A::Identifier>()) return n;
        }
        if (node.is<A::NamedType>() || node.is<A::ApplyType>()) {
            auto name = n->one("name").asText();
            auto key = resolve(scope, name);
            if (key != name) n = replace(n, "name", {A::Value(key)});
        }
        if (node.is<A::Block>()) {
            std::vector<A::Stmt> out;
            statements(node.as<A::Block>().statements(), scope, out);
            return replace(n, "statements", A::detail::pack(out));
        }
        if (node.is<A::FunctionDecl>() || node.is<A::LambdaExpr>() || node.is<A::MacroDecl>()) {
            for (auto& p : n->get("parameters")) {
                auto param = A::Syntax(p.asChild());
                auto name = param.is<A::Identifier>() ? param.as<A::Identifier>().name()
                    : param.as<A::Parameter>().name().name();
                scope.locals[name] = name;
            }
        }
        for (auto& field : n->schema().fields) {
            if (field.type != A::Type::Child || field.name == "name" || field.name == "member" ||
                field.name == "variants" || field.name == "modifiers" ||
                (node.is<A::MacroDecl>() && field.name == "parameters")) continue;
            auto values = n->get(field.name);
            bool changed = false;
            for (auto& value : values) {
                auto child = rewrite(A::Syntax(value.asChild()), scope);
                if (child == value.asChild()) continue;
                value = A::Value(child);
                changed = true;
            }
            if (changed) n = replace(n, field.name, std::move(values));
        }
        return n;
    }

    // Anonymous blocks introduce fresh bindings without moving the lifetime
    // of exported values into a shorter runtime cleanup region.
    void statements(const std::vector<A::Stmt>& input, Scope scope, std::vector<A::Stmt>& out,
                    Scope* enclosing = nullptr) {
        std::set<std::string> declared;
        NamespaceIndex local;
        for (auto stmt : input) {
            if (stmt.is<A::ImportDecl>() && !scope.quoted && index.load) {
                if (scope.localImports != &local.imports)
                    local.imports = scope.localImports ? *scope.localImports : index.imports;
                index.load(local, stmt.as<A::ImportDecl>().path());
                scope.localImports = &local.imports;
            }
            if (stmt.is<A::NamespaceDecl>()) {
                auto space = stmt.as<A::NamespaceDecl>();
                if (space.name()) throw std::invalid_argument("Named namespaces require module scope");
                auto nested = scope;
                statements(space.body().statements(), nested, out, &scope);
                continue;
            }
            bool publish = false;
            if (stmt.is<A::VisibleDecl>()) {
                auto visible = stmt.as<A::VisibleDecl>();
                auto level = access(visible.modifier().name());
                if (!enclosing || level == Access::Internal)
                    throw std::invalid_argument("Invalid local visibility");
                publish = level == Access::Public;
                stmt = visible.declaration();
            }
            auto n = rewrite(stmt, scope);
            if (stmt.is<A::VarDecl>() || stmt.is<A::ConstDecl>() || stmt.is<A::DirectInit>() || stmt.is<A::MoveDecl>()) {
                auto name = A::Identifier(n->one("name").asChild()).name();
                if (enclosing && !declared.insert(name).second)
                    throw std::invalid_argument("Duplicate local: " + name);
                auto key = enclosing && !publish ? "$local$" + std::to_string(serial++) + "$" + name : name;
                scope.locals[name] = key;
                if (publish) enclosing->locals[name] = key;
                if (key != name) n = rename(n, key);
            } else if (publish) throw std::invalid_argument("Expected a local binding");
            out.emplace_back(n);
        }
    }
};
}

void NamespaceIndex::import(const NamespaceIndex& source, const std::string& qualifier, bool samePackage) {
    for (auto& [path, binding] : source.exports) {
        if (binding.visibility == Access::Internal && !samePackage) continue;
        for (auto& alias : {path, join(qualifier, path)}) {
            auto [it, added] = imports.emplace(alias, binding);
            if (!added && it->second.key != binding.key) it->second.key.clear();
        }
    }
}

std::vector<AST::Stmt> NamespaceIndex::bindLocals(IR::IRContext& context, const std::vector<AST::Stmt>& items) {
    if (imports.empty() && std::ranges::none_of(items, needsBinding)) return items;
    Binder binder(*this, context, nullptr);
    std::vector<AST::Stmt> input, output;
    for (auto stmt : items) input.emplace_back(binder.copy(stmt.node()));
    Scope scope;
    binder.statements(input, scope, output);
    return output;
}

std::vector<AST::Decl> NamespaceIndex::bind(IR::IRContext& context, const IR::ModuleSymbol& module,
                                             const std::vector<AST::Decl>& declarations) {
    if (imports.empty() && std::ranges::none_of(declarations, [](auto d) {
            return !d.template is<A::ImportDecl>() && needsBinding(d);
        })) {
        for (auto d : declarations) {
            auto& lexical = scopes[d.node()];
            if (d.is<A::FunctionDecl>() && std::ranges::any_of(d.as<A::FunctionDecl>().modifiers(),
                    [](auto tag) { return tag.name() == "private"; }))
                lexical.visibility = Access::Private;
        }
        return declarations;
    }
    Binder binder(*this, context, &module);
    for (auto decl : declarations)
        binder.collect(AST::Decl(binder.copy(decl.node())), {}, Access::Public, {});
    std::vector<AST::Decl> result;
    for (auto& [decl, path, key, lexical] : binder.entries) {
        auto n = binder.rewrite(decl, {path, {}});
        if (!key.empty()) n = binder.rename(n, key);
        result.emplace_back(n);
        scopes.emplace(n, lexical);
    }
    return result;
}

}
