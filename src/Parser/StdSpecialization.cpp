#include "EliteGrammar.h"
#include "StandardLibrary.h"
#include "AST/EliteNodes.h"
#include "AST/Print.h"
#include <set>

namespace Elite::Sdf {
namespace {
namespace A = AST;

// Substitute typed syntax, never source substrings. Internal names cannot
// collide with user identifiers, including across multiple instantiations.
struct Instance {
    const A::Registry& registry;
    A::SourceRange site;
    std::string name;
    std::map<std::string, A::TypeExpr> types;

    std::string rename(const std::string& key) const {
        // Self and factory suffixes refer to this instance. A double
        // underscore qualifies an internal name, including make__Storage.
        if (key.ends_with("Self")) return key.substr(0, key.size() - 4) + name;
        if (key.starts_with("shared__")) return "$" + key.substr(8);
        if (auto pos = key.find("__"); pos != std::string::npos)
            return key.substr(0, pos) + name + "$" + key.substr(pos + 2);
        return key;
    }

    A::NodeRef instantiate(const A::Node& node) const {
        auto& schema = node.schema();
        if (schema.kind == A::NamedType::kindName()) {
            auto it = types.find(node.one("name").asText());
            if (it != types.end()) return it->second.node();
        }
        A::Fields fields;
        for (auto& field : schema.fields) {
            auto slot = node.get(field.name);
            for (auto& item : slot) {
                if (field.type == A::Type::Child)
                    item = A::Value(instantiate(*item.asChild()));
                else if (field.type == A::Type::Text && field.name == "name")
                    item = A::Value(rename(item.asText()));
            }
            fields.push_back(std::move(slot));
        }
        return registry.make(schema.kind, std::move(fields), site);
    }
};
struct Expansion {
    const Grammar::Parser& parser;
    const A::Registry& r;
    std::map<std::string, A::TemplateDecl> templates;
    std::map<std::string, std::string> anonymous;
    std::set<std::string> active;
    std::set<std::string> factories;
    std::vector<A::Stmt> out;

    std::map<std::string, std::set<std::string>> aliases;
    std::string definingPackage;

    std::string resolve(const std::string& path) const {
        if (path.find('.') != std::string::npos) return path;
        if (!definingPackage.empty() && templates.contains(definingPackage + path))
            return definingPackage + path;
        if (templates.contains(path) || !aliases.contains(path)) return path;
        auto& choices = aliases.at(path);
        if (choices.size() > 1) throw std::invalid_argument("Ambiguous template: " + path);
        return *choices.begin();
    }

    bool known(const std::string& path) const {
        if (path.starts_with("std.")) return Translater::standardTemplates.contains(path.substr(4));
        return templates.contains(resolve(path));
    }

    void expand(const std::string& path, const std::string& name,
                const std::vector<A::TypeExpr>& args, A::SourceRange site) {
        auto fail = [&](const std::string& why) {
            throw std::invalid_argument("line " + std::to_string(site.line) + ": " + path + " " + why);
        };
        if (!known(path)) fail("is not a standard template");
        if (!templates.contains(path)) {
            auto source = Translater::standardTemplates.at(path.substr(4));
            auto items = A::Program(parser.parse(source)).statements();
            if (items.size() != 1 || !items.front().is<A::TemplateDecl>())
                fail("requires one template declaration");
            auto decl = items.front().as<A::TemplateDecl>();
            if ("std." + decl.name().name() != path) fail("has a mismatched template name");
            templates.emplace(path, decl);
        }
        auto decl = templates.at(path);
        auto params = decl.parameters();
        if (params.size() != args.size()) fail("has wrong type argument count");
        Instance instance{r, site, name, {}};
        for (size_t i = 0; i < args.size(); ++i) {
            auto type = A::TypeExpr(rewrite(args[i].node()));
            if (!instance.types.emplace(params[i].name(), type).second) fail("has duplicate parameters");
        }
        if (!active.insert(path).second) fail("has a cyclic template dependency");
        auto previous = definingPackage;
        definingPackage = path.substr(0, path.rfind('.') + 1);
        for (auto item : decl.body().statements()) {
            if (item.is<A::FunctionDecl>() && item.as<A::FunctionDecl>().name().name() == "makeSelf")
                factories.insert(name);
            emit(A::Stmt(instance.instantiate(*item.node())));
        }
        definingPackage = previous;
        active.erase(path);
    }

    // Canonicalize anonymous applications within one source unit. Explicitly
    // named specializations always keep their own nominal identity.
    std::string application(A::ApplyType app) {
        auto path = resolve(app.name());
        auto args = app.arguments();
        for (auto& arg : args) arg = A::TypeExpr(rewrite(arg.node()));
        auto key = A::print(*app.withName(r, path).withArguments(r, args).node());
        if (auto it = anonymous.find(key); it != anonymous.end()) return it->second;
        auto name = "$template" + std::to_string(anonymous.size());
        anonymous.emplace(key, name);
        expand(path, name, args, app.node()->source);
        return name;
    }

    static std::string pathOf(A::Expr e) {
        if (e.is<A::Identifier>()) return e.as<A::Identifier>().name();
        if (!e.is<A::MemberExpr>()) return {};
        auto m = e.as<A::MemberExpr>();
        auto prefix = pathOf(m.object());
        return prefix.empty() ? "" : prefix + "." + m.member().name();
    }

    A::TypeExpr typeArgument(A::Expr e) {
        if (e.is<A::CallExpr>()) {
            auto call = e.as<A::CallExpr>();
            std::vector<A::TypeExpr> args;
            for (auto arg : call.arguments()) args.push_back(typeArgument(arg));
            return A::ApplyType(r, pathOf(call.callee()), args);
        }
        auto path = pathOf(e);
        if (path.empty()) throw std::invalid_argument("Expected template type argument");
        return A::NamedType(r, path);
    }

    A::NodeRef rewrite(A::NodeRef node) {
        A::Syntax s(node);
        if (s.is<A::ApplyType>() && known(s.as<A::ApplyType>().name()))
            return A::NamedType(r, application(s.as<A::ApplyType>())).node();
        if (s.is<A::CallExpr>()) {
            auto call = s.as<A::CallExpr>();
            if (call.callee().is<A::CallExpr>()) {
                auto inner = call.callee().as<A::CallExpr>();
                if (known(pathOf(inner.callee()))) {
                    auto app = typeArgument(inner).as<A::ApplyType>();
                    auto name = application(app);
                    auto factory = factories.contains(name) ? "make" + name : name;
                    node = call.withCallee(r, A::Identifier(r, factory)).node();
                }
            }
        }
        for (auto& field : node->schema().fields) {
            if (field.type != A::Type::Child) continue;
            auto values = node->get(field.name);
            bool changed = false;
            for (auto& value : values) {
                auto child = rewrite(value.asChild());
                if (child == value.asChild()) continue;
                value = A::Value(child);
                changed = true;
            }
            if (changed) node = r.replace(*node, field.name, std::move(values));
        }
        return node;
    }

    void emit(A::Stmt item) {
        if (item.is<A::StdSpecialization>()) {
            auto spec = item.as<A::StdSpecialization>();
            expand("std." + spec.family().name(), spec.name().name(), spec.arguments(), item.node()->source);
            return;
        }
        if (item.is<A::RecordSpecialization>()) {
            auto spec = item.as<A::RecordSpecialization>();
            auto path = resolve(spec.family().name());
            if (path.starts_with("std.") || templates.contains(path)) {
                expand(path, spec.name().name(), spec.arguments(), item.node()->source);
                return;
            }
        }
        out.emplace_back(rewrite(item.node()));
    }

    A::NodeRef run(A::Program program, const TemplateImports& imports) {
        for (auto& [package, nodes] : imports) {
            for (auto& node : nodes) {
                auto decl = A::TemplateDecl(node);
                auto name = decl.name().name();
                auto path = package + "." + name;
                if (!templates.emplace(path, decl).second)
                    throw std::invalid_argument("Duplicate template: " + path);
                aliases[name].insert(path);
            }
        }
        auto items = program.statements();
        for (auto item : items) {
            if (!item.is<A::TemplateDecl>()) continue;
            auto decl = item.as<A::TemplateDecl>();
            if (!templates.emplace(decl.name().name(), decl).second)
                throw std::invalid_argument("Duplicate template: " + decl.name().name());
        }
        for (auto item : items)
            if (!item.is<A::TemplateDecl>()) emit(item);
        return program.withStatements(r, out).node();
    }
};
}

AST::NodeRef specializeStandard(const Grammar::Parser& parser, AST::NodeRef root, const TemplateImports& imports) {
    return Expansion{parser, parser.astRegistry()}.run(A::Program(root), imports);
}
}
