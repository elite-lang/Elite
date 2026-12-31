#pragma once

#include "Schema.h"
#include <cstdint>
#include <memory>
#include <utility>

namespace Elite {
namespace AST {

struct SourceRange {
    std::size_t begin = 0, end = 0; // Half-open byte offsets.
    unsigned line = 0, column = 0; // One-based, zero for synthetic nodes.
};

class Node;
using NodeRef = std::shared_ptr<const Node>;

// References identify external entities without owning or traversing them.
struct Reference {
    std::string domain;
    std::uint64_t id;
};

class Value {
public:
    explicit Value(std::string s) : tag(Type::Text), text(std::move(s)) {}
    explicit Value(std::int64_t i) : tag(Type::Integer), number(i) {}
    explicit Value(NodeRef n) : tag(Type::Child), node(std::move(n)) {}
    explicit Value(Reference r) : tag(Type::Reference), ref(std::move(r)) {}

    Type type() const { return tag; }
    const std::string& asText() const { check(Type::Text); return text; }
    std::int64_t asInteger() const { check(Type::Integer); return number; }
    NodeRef asChild() const { check(Type::Child); return node; }
    const Reference& asReference() const { check(Type::Reference); return ref; }

private:
    void check(Type expected) const;
    Type tag;
    std::string text;
    std::int64_t number = 0;
    NodeRef node;
    Reference ref{};
};

using Slot = std::vector<Value>;
using Fields = std::vector<Slot>;

// One slot per schema field, including empty optional and repeated fields.
class Node {
public:
    const SourceRange source;
    const Schema& schema() const { return *descriptor; }
    const Slot& get(const std::string& name) const;
    const Value& one(const std::string& name) const;

private:
    friend class Registry;
    Node(std::shared_ptr<const Schema> schema, Fields data, SourceRange range)
        : source(range), descriptor(std::move(schema)), fields(std::move(data)) {}
    Node(const Node&) = delete;
    std::size_t index(const std::string& name) const;
    std::shared_ptr<const Schema> descriptor;
    Fields fields;
};

}
}
