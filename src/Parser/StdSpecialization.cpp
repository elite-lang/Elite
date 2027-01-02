#include "EliteGrammar.h"
#include "StandardLibrary.h"
#include "BundledRules.h"
#include "Translater/EmbeddedSyntax.h"
#include "AST/EliteNodes.h"
#include "AST/Print.h"
#include "AST/TypeSyntax.h"
#include "AST/ValueBindings.h"
#include "Translater/TemplateEvaluation.h"
#include "IR/Reflection.h"
#include "TypeSystem/Instantiation.h"
#include <set>
#include <charconv>
#include <algorithm>

namespace Elite::Sdf {
namespace {
namespace A = AST;

A::Syntax generate(const A::Registry& r, const std::string& entry, const std::vector<A::Syntax>& inputs) {
    static const A::Program rules(loadRules(templateRules));
    return Translater::invokeEmbedded(r, rules, entry, inputs);
}

struct Expansion {
    const Grammar::Parser& parser;
    const A::Registry& r;
    IR::TypeContext& types;
    std::map<std::string, A::TemplateDecl> templates;
    TypeSystem::InstanceCache<std::string> anonymous;
    std::set<std::string> stablePackages;
    std::map<std::string, std::string> importedTypes;
    std::set<std::string> standardProviders;
    std::set<std::string> shared;
    std::set<std::string> active;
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

    const Translater::TemplateEvaluation* evaluation = nullptr;
    struct Scope {
        std::map<std::string, A::Expr> aliases;
        A::ValueBindings values;
    } scope;

    void remember(A::Syntax item, bool local) {
        if (item.is<A::VarDecl>()) {
            auto d = item.as<A::VarDecl>();
            auto name = d.name().name();
            scope.aliases.erase(name);
            if (d.initializer()) scope.aliases.emplace(name, d.initializer().value());
            if (local) scope.values[name] = std::nullopt;
        } else if (item.is<A::ConstDecl>()) {
            auto d = item.as<A::ConstDecl>();
            auto name = d.name().name();
            scope.aliases.insert_or_assign(name, d.initializer());
            if (local) {
                // Freeze references before a nested block shadows them. A
                // runtime dependency is diagnosed only when the value is used.
                try { scope.values[name] = A::Expr(A::bindValues(r, d.initializer(), scope.values)); }
                catch (const std::invalid_argument&) { scope.values[name] = std::nullopt; }
            }
        }
    }

    // Type syntax is also used for ambiguous arguments such as N or size(4).
    // The declaration determines which interpretation is required.
    A::Expr expression(A::TypeExpr arg) {
        if (arg.is<A::ValueArgument>()) return arg.as<A::ValueArgument>().expression();
        if (!arg.is<A::NamedType>() && !arg.is<A::ApplyType>())
            throw std::invalid_argument("Expected a constant expression");
        auto path = arg.node()->one("name").asText();
        if (!path.empty() && path.front() >= '0' && path.front() <= '9') {
            int64_t n;
            auto end = path.data() + path.size();
            auto parsed = std::from_chars(path.data(), end, n);
            if (parsed.ec == std::errc::result_out_of_range) return A::WideIntLiteral(r, path);
            if (parsed.ec != std::errc{} || parsed.ptr != end)
                throw std::invalid_argument("Invalid Int template argument: " + path);
            return A::IntLiteral(r, n);
        }
        auto dot = path.find('.');
        A::Expr result = A::Identifier(r, path.substr(0, dot));
        while (dot != std::string::npos) {
            auto start = dot + 1;
            dot = path.find('.', start);
            result = A::MemberExpr(r, result, A::Identifier(r, path.substr(start, dot - start)));
        }
        if (arg.is<A::NamedType>()) return result;
        std::vector<A::Expr> values;
        for (auto a : arg.as<A::ApplyType>().arguments()) values.push_back(expression(a));
        return A::CallExpr(r, result, values);
    }

    struct Request {
        TypeSystem::InstanceKey key;
        std::vector<A::Syntax> parameters;
        std::vector<A::TypeExpr> arguments;

        A::Sequence names(const A::Registry& r) const { return A::Sequence(r, parameters); }
        A::Sequence values(const A::Registry& r) const {
            return A::Sequence(r, std::vector<A::Syntax>(arguments.begin(), arguments.end()));
        }
    };

    Request prepare(const std::string& path, const std::vector<A::TypeExpr>& args, A::SourceRange site) {
        auto decl = lookup(path, site);
        auto params = decl.parameters();
        auto error = [&](const std::string& why) {
            return std::invalid_argument("line " + std::to_string(site.line) + ": " + path + " " + why);
        };
        std::vector<A::TypeExpr> prefix;
        if (args.size() < params.size() && evaluation && evaluation->infer &&
            std::ranges::all_of(params, [](A::Syntax p) { return p.is<A::Parameter>(); })) {
            try {
                prefix = evaluation->infer(r, params, params.size() - args.size(), [&](size_t i) {
                    return A::Expr(A::bindValues(r, expression(args.at(i)), scope.values));
                });
            } catch (const std::invalid_argument& e) {
                throw error("has wrong type argument count: " + std::string(e.what()));
            }
        }
        if (params.size() != prefix.size() + args.size()) throw error("has wrong type argument count");
        Request request{TypeSystem::InstanceKey(decl.node())};
        std::set<std::string> seen;
        for (size_t i = 0; i < params.size(); ++i) {
            auto p = params[i];
            std::string kind = "Type";
            if (p.is<A::Parameter>()) {
                auto param = p.as<A::Parameter>();
                if (!param.modifiers().empty() || param.defaultValue())
                    throw error("does not support parameter modifiers or defaults");
                kind = param.type().is<A::NamedType>() ? param.type().as<A::NamedType>().name()
                                                      : "value";
                p = param.name();
            }
            auto id = p.as<A::Identifier>().name();
            if (!seen.insert(id).second) throw error("has duplicate parameters");
            auto arg = i < prefix.size() ? prefix[i] : args[i - prefix.size()];
            if (kind != "Type") {
                if (!evaluation) throw error("Missing template evaluation context");
                try {
                    auto annotation = params[i].as<A::Parameter>().type();
                    if (!request.parameters.empty()) {
                        auto bound = generate(r, "bindParameters", {annotation, request.names(r), request.values(r)});
                        annotation = A::TypeExpr(bound.node());
                        if (annotation.is<A::ValueArgument>())
                            throw std::invalid_argument("Expected a type for " + id);
                    }
                    // Only the annotation sees the preceding formals. The
                    // explicit argument always belongs to the caller.
                    auto expr = A::Expr(A::bindValues(r, expression(arg), scope.values));
                    auto binding = evaluation->value(r, expr, annotation, request.key);
                    request.parameters.push_back(p);
                    request.arguments.emplace_back(A::ValueArgument(r, binding));
                } catch (const std::invalid_argument& e) {
                    throw error("requires a compile-time " + kind + " for " + id + ": " + e.what());
                }
                continue;
            }
            if (arg.is<A::NamedType>()) {
                auto name = arg.as<A::NamedType>().name();
                if (auto it = scope.aliases.find(name); it != scope.aliases.end())
                    arg = A::typeSyntax(r, it->second);
            }
            if (arg.is<A::ValueArgument>() || (arg.is<A::NamedType>() &&
                arg.as<A::NamedType>().name().find_first_of("0123456789") == 0))
                throw error("Expected template type argument for " + id);
            arg = A::TypeExpr(rewrite(arg.node()));
            auto type = arg.is<A::NamedType>() ? IR::builtinType(types, arg.as<A::NamedType>().name()) : nullptr;
            if (!type && evaluation) type = evaluation->type(arg);
            if (type) {
                request.key.bind(*type);
                auto canonical = IR::typeName(*type);
                if (IR::builtinType(types, canonical) == type) arg = A::NamedType(r, canonical);
            } else request.key.arguments.emplace_back(A::print(*arg.node()));
            request.parameters.push_back(p);
            request.arguments.push_back(arg);
        }
        return request;
    }

    void expand(const std::string& path, const std::string& name,
                const std::vector<A::TypeExpr>& args, A::SourceRange site) {
        instantiate(path, name, prepare(path, args, site), site);
    }

    void instantiate(const std::string& path, const std::string& name, const Request& request, A::SourceRange site) {
        auto decl = lookup(path, site);
        if (!active.insert(path).second)
            throw std::invalid_argument("line " + std::to_string(site.line) + ": " + path + " has a cyclic template dependency");
        auto previous = definingPackage;
        definingPackage = path.substr(0, path.rfind('.') + 1);
        // Rebase the body only. Supplied arguments keep their own
        // locations as they pass through the embedded generator.
        Translater::SyntaxEditor source{r};
        source.site = site;
        auto body = A::Block(source.adopt(decl.body().node()));
        auto generated = generate(r, "expand", {body, A::Identifier(r, name), request.names(r), request.values(r)});
        for (auto item : generated.as<A::Block>().statements()) emit(item);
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
        auto request = prepare(path, app.arguments(), app.node()->source);
        if (auto name = sharedName(path, request.arguments); !name.empty()) {
            if (shared.insert(name).second) out.emplace_back(A::ImportDecl(r, name));
            return name;
        }
        auto& key = request.key;
        if (auto found = anonymous.find(key)) return *found;
        auto name = "$template" + std::to_string(anonymous.size());
        auto pending = anonymous.begin(std::move(key), name, path);
        instantiate(path, name, request, app.node()->source);
        pending.publish(name);
        return name;
    }

    A::NodeRef rewrite(A::NodeRef node) {
        A::Syntax s(node);
        if (s.is<A::ApplyType>() && known(s.as<A::ApplyType>().name()))
            return A::NamedType(r, application(s.as<A::ApplyType>())).node();
        if (s.is<A::CallExpr>()) {
            auto call = s.as<A::CallExpr>();
            if (call.callee().is<A::CallExpr>()) {
                auto inner = call.callee().as<A::CallExpr>();
                auto path = A::expressionPath(inner.callee());
                if (known(path)) {
                    auto decl = lookup(resolve(path), inner.node()->source);
                    auto app = generate(r, "application", {inner});
                    auto name = application(app.as<A::ApplyType>());
                    auto result = generate(r, "construct", {call, decl.body(), A::Identifier(r, name)});
                    node = result.as<A::CallExpr>().node();
                }
            }
        }
        std::optional<Scope> outer;
        if (s.is<A::Block>() || s.is<A::FunctionDecl>() || s.is<A::LambdaExpr>()) {
            outer = scope;
            if (!s.is<A::Block>()) {
                for (auto& value : node->get("parameters")) {
                    auto name = A::Parameter(value.asChild()).name().name();
                    scope.values[name] = std::nullopt;
                    scope.aliases.erase(name);
                }
            }
        }
        for (auto& field : node->schema().fields) {
            if (field.type != A::Type::Child) continue;
            auto values = node->get(field.name);
            bool changed = false;
            for (auto& value : values) {
                auto child = rewrite(value.asChild());
                if (s.is<A::Block>()) remember(A::Syntax(child), true);
                if (child == value.asChild()) continue;
                value = A::Value(child);
                changed = true;
            }
            if (changed) node = r.replace(*node, field.name, std::move(values));
        }
        if (outer) scope = std::move(*outer);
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
        evaluation = imports.evaluation;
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
        for (auto item : items) {
            if (item.is<A::TemplateDecl>()) continue;
            emit(item);
            remember(item, false);
        }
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
