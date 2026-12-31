#pragma once

#include "Registry.h"
#include <algorithm>
#include <stdexcept>

namespace Elite {
namespace AST {

// Views own only a handle. Converting from the generic API checks the boundary.
class Syntax {
public:
    explicit Syntax(NodeRef n) : handle(std::move(n)) {
        if (!handle) throw std::invalid_argument("Null syntax node");
    }
    NodeRef node() const { return handle; }
    const std::string& kind() const { return handle->schema().kind; }

    template<class T> bool is() const { return kind() == T::kindName(); }
    template<class T> T as() const { return T(handle); }

protected:
    void requireCategory(const std::string& category) const {
        const auto& groups = handle->schema().categories;
        if (std::find(groups.begin(), groups.end(), category) == groups.end())
            throw std::invalid_argument(kind() + ": expected " + category);
    }

    template<class T> std::vector<T> children(const char* name) const {
        std::vector<T> result;
        for (const auto& v : handle->get(name)) result.emplace_back(v.asChild());
        return result;
    }

private:
    NodeRef handle;
};

template<class T>
class OptionalChild {
public:
    OptionalChild() = default;
    OptionalChild(const T& child) : handle(child.node()) {}
    explicit operator bool() const { return bool(handle); }
    T value() const { return T(handle); }
    Slot slot() const { return handle ? Slot{Value(handle)} : Slot{}; }
    static OptionalChild read(const Slot& values) {
        if (values.empty()) return {};
        return T(values.at(0).asChild());
    }

private:
    NodeRef handle;
};

namespace detail {
template<class T> Slot pack(const std::vector<T>& children) {
    Slot result;
    result.reserve(children.size());
    for (const auto& child : children) result.emplace_back(child.node());
    return result;
}
}

}
}
