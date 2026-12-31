#pragma once

#include "Sdf.h"

namespace Elite::Sdf {

// Compiled once per grammar. No per-input state survives implosion.
class Imploder {
public:
    Imploder(std::span<const Production> productions, AstBindings bindings);
    AST::NodeRef implode(const Result& forest, std::string_view input) const;
    const AST::Registry& astRegistry() const { return registry; }

private:
    struct Action {
        AstBinding binding;
        bool generic = false;
    };
    AST::Registry registry;
    std::vector<Action> actions;
};

} // namespace Elite::Sdf
