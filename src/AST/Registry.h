#pragma once

#include "Node.h"
#include <unordered_map>
#include <unordered_set>

namespace Elite {
namespace AST {

class Registry {
public:
    void category(const std::string& name);
    bool hasCategory(const std::string& name) const { return categories.contains(name); }
    void define(Schema schema);
    bool contains(const std::string& kind) const { return schemas.contains(kind); }
    const Schema& lookup(const std::string& kind) const;
    NodeRef make(const std::string& kind, Fields fields, SourceRange source = {}) const;
    NodeRef replace(const Node& node, const std::string& field, Slot values) const;

private:
    std::unordered_set<std::string> categories;
    std::unordered_map<std::string, std::shared_ptr<const Schema>> schemas;
};

}
}
