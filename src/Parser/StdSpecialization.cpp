#include "EliteGrammar.h"
#include "StandardLibrary.h"
#include "AST/EliteNodes.h"
#include "AST/Print.h"
#include "IR/Reflection.h"
#include <set>
#include <charconv>
#include <algorithm>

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

    bool vectorStorage = false;

    std::string rename(const std::string& key) const {
        // Self and factory suffixes refer to this instance. A double
        // underscore qualifies an internal name, including make__Storage.
        if (vectorStorage && key.starts_with("storage__")) return "$storage." + key.substr(9);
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
    IR::TypeContext& types;
    std::map<std::string, A::TemplateDecl> templates;
    std::map<std::string, std::string> anonymous;
    std::set<std::string> stablePackages;
    std::map<std::string, std::string> importedTypes;
    std::set<std::string> standardProviders;
    std::set<std::string> shared;
    std::set<std::string> active;
    std::set<std::string> factories;
    std::vector<A::Stmt> out;

    std::map<std::string, std::set<std::string>> aliases;
    std::string definingPackage;
    const Instance* enclosing = nullptr;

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

    A::TemplateDecl lookup(const std::string& path, A::SourceRange site) {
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
        return templates.at(path);
    }

    void expand(const std::string& path, const std::string& name,
                const std::vector<A::TypeExpr>& args, A::SourceRange site) {
        auto decl = lookup(path, site);
        auto fail = [&](const std::string& why) {
            throw std::invalid_argument("line " + std::to_string(site.line) + ": " + path + " " + why);
        };
        auto params = decl.parameters();
        if (params.size() != args.size()) fail("has wrong type argument count");
        Instance instance{r, site, name, {}, path == "std.Vector"};
        for (size_t i = 0; i < args.size(); ++i) {
            auto type = A::TypeExpr(rewrite(args[i].node()));
            if (!instance.types.emplace(params[i].name(), type).second) fail("has duplicate parameters");
        }
        if (!active.insert(path).second) fail("has a cyclic template dependency");
        auto previous = definingPackage;
        auto parent = enclosing;
        enclosing = &instance;
        definingPackage = path.substr(0, path.rfind('.') + 1);
        for (auto item : decl.body().statements()) {
            if (item.is<A::FunctionDecl>() && item.as<A::FunctionDecl>().name().name() == "makeSelf")
                factories.insert(name);
            emit(A::Stmt(instance.instantiate(*item.node())));
        }
        enclosing = parent;
        definingPackage = previous;
        active.erase(path);
    }

    // Only templates whose dependencies are closed over the standard library
    // can be moved out of the caller. Never key a nominal type by its spelling.
    std::string sharedName(const std::string& path, const std::vector<A::TypeExpr>& args) {
        if (auto provider = Translater::templateProviders.find(path); provider != Translater::templateProviders.end()) {
            if (!standardProviders.contains(provider->second)) return {};
            // A record key may use caller-defined overloads even with std.hash imported.
            if (provider->second == "@std.hash") {
                if (args.empty() || !args.front().is<A::NamedType>()) return {};
                auto key = IR::builtinType(types, args.front().as<A::NamedType>().name());
                if (!key) return {};
                auto canonical = IR::typeName(*key);
                if (canonical != "Bool" && canonical != "Int32" && canonical != "String") return {};
            }
        } else if (!Translater::closedTemplates.contains(path)) return {};
        std::string name = std::string(instancePrefix) + path.substr(4);
        for (auto arg : args) {
            if (!arg.is<A::NamedType>()) return {};
            auto key = arg.as<A::NamedType>().name();
            if (auto type = IR::builtinType(types, key)) {
                name += "$" + IR::typeName(*type);
                continue;
            }
            // Preserve the complete child key, including its argument boundaries.
            // Qualified names use '$' for dots so the result is a single identifier.
            if (auto imported = importedTypes.find(key); imported != importedTypes.end())
                key = imported->second;
            if (!shared.contains(key)) {
                auto dot = key.rfind('.');
                if (dot == std::string::npos || !stablePackages.contains(key.substr(0, dot))) return {};
                std::replace(key.begin(), key.end(), '.', '$');
            }
            name += "$" + std::to_string(key.size()) + "_" + key;
        }
        return name;
    }

    std::string application(A::ApplyType app) {
        auto path = resolve(app.name());
        auto args = app.arguments();
        for (auto& arg : args) arg = A::TypeExpr(rewrite(arg.node()));
        if (auto name = sharedName(path, args); !name.empty()) {
            if (shared.insert(name).second) {
                auto decl = lookup(path, app.node()->source);
                for (auto item : decl.body().statements())
                    if (item.is<A::FunctionDecl>() && item.as<A::FunctionDecl>().name().name() == "makeSelf")
                        factories.insert(name);
                out.emplace_back(A::ImportDecl(r, name));
            }
            return name;
        }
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
        // Match TypeArg in the grammar for nested factories such as
        // Vector(Buffer(Int, 4))(), whose inner arguments are expressions.
        if (e.is<A::IntLiteral>()) return A::NamedType(r, std::to_string(e.as<A::IntLiteral>().value()));
        if (e.is<A::CallExpr>()) {
            auto call = e.as<A::CallExpr>();
            std::vector<A::TypeExpr> args;
            for (auto arg : call.arguments()) args.push_back(typeArgument(arg));
            return A::ApplyType(r, pathOf(call.callee()), args);
        }
        auto path = pathOf(e);
        if (path.empty()) throw std::invalid_argument("Expected template type argument");
        // The inner call of Vector(T)() carries type syntax in expression
        // position. Substitute only here, never in ordinary value arguments.
        if (enclosing && enclosing->types.contains(path)) return enclosing->types.at(path);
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
        stablePackages = imports.stablePackages;
        importedTypes = imports.importedTypes;
        standardProviders = imports.standardProviders;
        // Local declarations win over imports, including forward references.
        // Leave generated declarations in their original scope when uncertain.
        for (auto item : program.statements()) {
            if (item.is<A::VisibleDecl>()) item = item.as<A::VisibleDecl>().declaration();
            if (item.is<A::ExpansionDecl>()) {
                importedTypes.clear();
                standardProviders.clear();
                continue;
            }
            if (item.is<A::FunctionDecl>()) {
                for (auto param : item.as<A::FunctionDecl>().parameters())
                    importedTypes.erase(param.name().name());
            }
            for (auto& field : item.node()->schema().fields) {
                if (field.name != "name" || field.type != A::Type::Child) continue;
                for (auto value : item.node()->get(field.name)) {
                    auto id = A::Syntax(value.asChild());
                    if (!id.is<A::Identifier>()) continue;
                    auto name = id.as<A::Identifier>().name();
                    importedTypes.erase(name);
                    if (name == "hashKey" || name == "keysEqual") standardProviders.erase("@std.hash");
                    if (name == "freshArenaEpoch" || name == "invalidArenaId" || name == "ArenaId")
                        standardProviders.erase("@std.memory");
                }
            }
        }
        for (auto& [package, nodes] : imports.declarations) {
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

AST::NodeRef specializeStandard(const Grammar::Parser& parser, AST::NodeRef root, const TemplateImports& imports, IR::TypeContext& types) {
    return Expansion{parser, parser.astRegistry(), types}.run(A::Program(root), imports);
}

// Reconstruct the same module from an import recorded in a published ELP.
AST::NodeRef standardInstance(const Grammar::Parser& parser, const std::string& name, IR::TypeContext& types) {
    auto& registry = parser.astRegistry();
    Expansion expansion{parser, registry, types};
    std::string_view input(name);
    input.remove_prefix(instancePrefix.size());
    auto family = std::string(input.substr(0, input.find('$')));
    input.remove_prefix(family.size());
    std::vector<AST::TypeExpr> args;
    auto invalid = [&] { return std::invalid_argument("Invalid standard template instance: " + name); };
    while (!input.empty()) {
        if (input.front() != '$') throw invalid();
        input.remove_prefix(1);
        std::string arg;
        if (!input.empty() && input.front() >= '0' && input.front() <= '9') {
            size_t length;
            auto end = input.data() + input.size();
            auto [next, error] = std::from_chars(input.data(), end, length);
            if (error != std::errc{} || next == end || *next != '_') throw invalid();
            input.remove_prefix(next + 1 - input.data());
            if (length > input.size()) throw invalid();
            arg = input.substr(0, length);
            input.remove_prefix(length);
            if (arg.starts_with(instancePrefix)) {
                if (expansion.shared.insert(arg).second)
                    expansion.out.emplace_back(AST::ImportDecl(registry, arg));
            } else {
                std::replace(arg.begin(), arg.end(), '$', '.');
                auto dot = arg.rfind('.');
                if (dot == std::string::npos) throw invalid();
                auto package = arg.substr(0, dot);
                if (expansion.stablePackages.insert(package).second)
                    expansion.out.emplace_back(AST::ImportDecl(registry, package));
            }
        } else {
            arg = input.substr(0, input.find('$'));
            input.remove_prefix(arg.size());
            if (!IR::builtinType(types, arg)) throw invalid();
        }
        args.emplace_back(AST::NamedType(registry, arg));
    }
    auto path = "std." + family;
    if (auto provider = Translater::templateProviders.find(path); provider != Translater::templateProviders.end()) {
        expansion.standardProviders.insert(provider->second);
        expansion.out.emplace_back(AST::ImportDecl(registry, provider->second));
    }
    if (expansion.sharedName(path, args) != name) throw invalid();
    expansion.expand(path, name, args, {});
    return AST::Program(registry, expansion.out).node();
}
}
