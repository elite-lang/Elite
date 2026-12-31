#include "EliteGrammar.h"
#include "StandardLibrary.h"
#include "AST/EliteNodes.h"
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

    std::string rename(const std::string& key) const {
        if (key == "Self") return name;
        // Overloaded accessors reserved for the result syntax expansion.
        if (key == "__payloadOf" || key == "__failed" || key == "__resultValue" || key == "__resultError")
            return "$" + key.substr(2);
        for (std::string prefix : {"make", "some", "none", "ok", "err"})
            if (key == prefix + "Self") return prefix + name;
        for (std::string prefix : {"some", "none"})
            for (std::string part : {"Value", "Error"})
                if (key == "__" + prefix + part) return prefix + name + "$" + part;
        if (key == "__makeStorage") return "make" + name + "$Storage";
        if (key.starts_with("__")) return name + "$" + key.substr(2);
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
}

AST::NodeRef specializeStandard(const Grammar::Parser& parser, AST::NodeRef root) {
    A::Program program(root);
    auto items = program.statements();
    if (std::ranges::none_of(items, [](A::Stmt s) { return s.is<A::StdSpecialization>(); }))
        return root;
    auto& r = parser.astRegistry();
    std::vector<A::Stmt> out;
    std::map<std::string, A::Program> parsed;
    auto emit = [&](const std::string& family, const Instance& instance) {
        if (!parsed.contains(family))
            parsed.emplace(family, A::Program(parser.parse(Translater::standardTemplates.at(family))));
        for (auto stmt : parsed.at(family).statements())
            out.emplace_back(instance.instantiate(*stmt.node()));
    };
    for (auto item : items) {
        if (!item.is<A::StdSpecialization>()) {
            out.push_back(item);
            continue;
        }
        auto spec = item.as<A::StdSpecialization>();
        auto name = spec.name().name();
        auto family = spec.family().name();
        auto args = spec.arguments();
        auto site = item.node()->source;
        auto error = [&](const std::string& what) {
            throw std::invalid_argument("line " + std::to_string(site.line) + ": std." + family + " " + what);
        };
        if (!Translater::standardTemplates.contains(family)) error("is not a standard template");
        bool binary = family == "HashMap" || family == "Map" || family == "Result" || family == "Pair";
        if (args.size() != (binary ? 2u : 1u)) error("has wrong type argument count");
        if (family == "HashMap") {
            emit(family, {r, site, name, {{"K", args[0]}, {"V", args[1]}}});
        } else if (family == "HashSet") {
            emit("HashMap", {r, site, name + "$Storage", {{"K", args[0]}, {"V", A::NamedType(r, "Bool")}}});
            emit(family, {r, site, name, {{"K", args[0]}}});
        } else if (family == "Pair" || family == "Result") {
            if (family == "Result") {
                emit("Option", {r, site, name + "$Value", {{"T", args[0]}}});
                emit("Option", {r, site, name + "$Error", {{"T", args[1]}}});
            }
            emit(family, {r, site, name, {{"T", args[0]}, {"U", args[1]}}});
        } else if (family == "Deque" || family == "Vector" || family == "Option" || family == "Arena") {
            emit(family, {r, site, name, {{"T", args[0]}}});
        } else {
            auto element = family == "Map" ? A::TypeExpr(A::NamedType(r, name + "$Entry")) : args[0];
            emit("Vector", {r, site, name + "$Storage", {{"T", element}}});
            Instance instance{r, site, name, {{"K", args[0]}}};
            if (family == "Map") instance.types.emplace("V", args[1]);
            emit(family, instance);
        }
    }
    return program.withStatements(r, out).node();
}
}
