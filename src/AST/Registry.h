#pragma once

#include "Node.h"
#include <unordered_map>
#include <unordered_set>

namespace Elite {
namespace AST {

class Registry {
public:
    void category(const std::string& name);
    void define(Schema schema);
    const Schema& lookup(const std::string& kind) const;
    NodeRef make(const std::string& kind, Fields fields) const;
    NodeRef replace(const Node& node, const std::string& field, Slot values) const;

private:
    std::unordered_set<std::string> categories;
    std::unordered_map<std::string, std::shared_ptr<const Schema>> schemas;
};

}
}
