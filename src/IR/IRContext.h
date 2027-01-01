#pragma once

#include <cstdint>
#include <memory>
#include <stdexcept>
#include <string>
#include <utility>
#include <type_traits>
#include <vector>
#include <unordered_map>

namespace Elite {
namespace IR {

struct Origin {
    std::uint64_t syntaxId = 0;
    std::uint64_t generatedFrom = 0;
    std::string file;
    unsigned line = 0;
    unsigned column = 0;
};

class IRContext;
struct IRNode {
    const IRContext& context;
    const std::uint64_t id;
    const Origin origin;
    virtual ~IRNode() = default;
    IRNode(const IRNode&) = delete;
    IRNode& operator=(const IRNode&) = delete;

protected:
    IRNode(IRContext& ctx, Origin source);
};

struct Type;
struct TypeSymbol;
struct StructDecl;

// Stable addresses for the entire compilation. References never own their targets.
class IRContext {
    friend struct IRNode;
    friend class TypeContext;
    std::uint64_t nextId = 1;
    std::vector<std::unique_ptr<IRNode>> nodes;
    std::vector<const Type*> types;
    std::unordered_map<const TypeSymbol*, const StructDecl*> definitions;

    // Validate links before forwarding arguments into the node constructor.
    void checkLink(const IRNode& n) const { check(n); }
    void checkLink(const IRNode* n) const { if (n) check(*n); }

    template<class T>
    void checkLink(const std::vector<const T*>& links) const {
        for (auto link : links) {
            if (!link) throw std::invalid_argument("Null IR link");
            check(*link);
        }
    }

    template<class T>
    typename std::enable_if<!std::is_base_of<IRNode, T>::value &&
                            !std::is_convertible<T, const IRNode*>::value>::type
    checkLink(const T&) const {}

public:
    const StructDecl& definition(const TypeSymbol& symbol) const;
    // Half-open allocation intervals let a client associate a group of
    // newly created nodes with a source expansion without modifying nodes.
    std::uint64_t nextNodeId() const noexcept { return nextId; }
    IRContext() = default;
    IRContext(const IRContext&) = delete;
    IRContext& operator=(const IRContext&) = delete;

    template<class T, class... Args>
    const T& create(Origin origin, Args&&... args) {
        const int checked[] = {0, (checkLink(args), 0)...};
        (void)checked;
        auto node = std::make_unique<T>(*this, std::move(origin), std::forward<Args>(args)...);
        const T& result = *node;
        nodes.push_back(std::move(node));
        return result;
    }

    void check(const IRNode& n) const {
        if (&n.context != this) throw std::invalid_argument("Foreign IR context");
    }
};

inline IRNode::IRNode(IRContext& ctx, Origin source)
    : context(ctx), id(ctx.nextId++), origin(std::move(source)) {}

}
}
