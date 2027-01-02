#include "Registry.h"
#include <algorithm>
#include <stdexcept>

namespace Elite {
namespace AST {

void Value::check(Type expected) const {
    if (tag != expected) throw std::logic_error("AST value type mismatch");
}

std::size_t Node::index(const std::string& name) const {
    for (std::size_t i = 0; i < fields.size(); ++i)
        if (schema().fields[i].name == name) return i;
    throw std::invalid_argument(schema().kind + ": unknown field " + name);
}

const Slot& Node::get(const std::string& name) const {
    return fields[index(name)];
}

const Value& Node::one(const std::string& name) const {
    const auto& slot = get(name);
    if (slot.size() != 1)
        throw std::logic_error(schema().kind + "." + name + ": expected one value");
    return slot.front();
}

void Registry::category(const std::string& name) {
    if (name.empty() || !categories.insert(name).second)
        throw std::invalid_argument("Invalid or duplicate category: " + name);
}

void Registry::define(Schema schema) {
    if (schema.kind.empty() || schemas.count(schema.kind))
        throw std::invalid_argument("Invalid or duplicate kind: " + schema.kind);
    for (const auto& category : schema.categories)
        if (!categories.count(category))
            throw std::invalid_argument(schema.kind + ": unknown category " + category);

    std::unordered_set<std::string> names;
    for (const auto& f : schema.fields) {
        const auto path = schema.kind + "." + f.name;
        if (f.name.empty() || !names.insert(f.name).second)
            throw std::invalid_argument(path + ": invalid or duplicate field");
        if (f.match == Match::ExactKind &&
            (f.type != Type::Child || (f.target != schema.kind && !schemas.count(f.target))))
            throw std::invalid_argument(path + ": invalid child kind " + f.target);
        if (f.type == Type::Child && f.match == Match::Category && !categories.count(f.target))
            throw std::invalid_argument(path + ": unknown category " + f.target);
        if ((f.type == Type::Reference || f.type == Type::Child) != !f.target.empty())
            throw std::invalid_argument(path + ": invalid target");
    }
    auto descriptor = std::make_shared<const Schema>(std::move(schema));
    order.push_back(descriptor->kind);
    schemas.emplace(descriptor->kind, descriptor);
}

const Schema& Registry::lookup(const std::string& kind) const {
    auto it = schemas.find(kind);
    if (it == schemas.end()) throw std::invalid_argument("Unknown kind: " + kind);
    return *it->second;
}

const std::string& Registry::kindAt(std::size_t index) const {
    if (index >= order.size()) throw std::invalid_argument("Syntax kind index out of bounds");
    return order[index];
}

NodeRef Registry::make(const std::string& kind, Fields fields, SourceRange source) const {
    const auto& schema = lookup(kind);
    if (fields.size() != schema.fields.size())
        throw std::invalid_argument(kind + ": wrong field count");

    for (std::size_t i = 0; i < fields.size(); ++i) {
        const auto& f = schema.fields[i];
        const auto& slot = fields[i];
        const auto path = kind + "." + f.name;
        if ((slot.empty() && (f.count == Count::One || f.count == Count::OneOrMore)) ||
            (slot.size() > 1 && (f.count == Count::One || f.count == Count::Optional)))
            throw std::invalid_argument(path + ": wrong cardinality");

        for (const auto& value : slot) {
            if (value.type() != f.type)
                throw std::invalid_argument(path + ": wrong value type");
            if (f.type == Type::Reference && value.asReference().domain != f.target)
                throw std::invalid_argument(path + ": expected reference to " + f.target);
            if (f.type != Type::Child) continue;

            auto child = value.asChild();
            if (!child || &lookup(child->schema().kind) != &child->schema())
                throw std::invalid_argument(path + ": null or foreign child");
            const auto& groups = child->schema().categories;
            const bool matches = f.match == Match::ExactKind
                ? child->schema().kind == f.target
                : std::find(groups.begin(), groups.end(), f.target) != groups.end();
            if (!matches)
                throw std::invalid_argument(path + ": expected " + f.target +
                                            ", got " + child->schema().kind);
        }
    }
    return NodeRef(new Node(schemas.at(kind), std::move(fields), source));
}

NodeRef Registry::replace(const Node& node, const std::string& field, Slot values) const {
    if (&lookup(node.schema().kind) != &node.schema())
        throw std::invalid_argument("Foreign node: " + node.schema().kind);
    auto fields = node.fields;
    fields[node.index(field)] = std::move(values);
    return make(node.schema().kind, std::move(fields), node.source);
}

}
}
