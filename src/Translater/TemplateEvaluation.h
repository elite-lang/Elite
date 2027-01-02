#pragma once
#include "AST/EliteNodes.h"
#include <functional>

namespace Elite::IR { struct Type; }

namespace Elite::TypeSystem { struct InstanceKey; }
namespace Elite::Translater {
// Borrowed during expansion of one source unit. Types unavailable before
// declaration lowering keep their syntax. Value arguments must be constant.
struct TemplateEvaluation {
    std::function<bool(AST::Expr)> condition;
    std::function<std::vector<AST::Expr>(const AST::Registry&, AST::Expr)> elements;
    std::function<void(AST::Program)> activate;
    std::function<const IR::Type*(AST::TypeExpr)> type;
    std::function<std::vector<AST::TypeExpr>(const AST::Registry&, const std::vector<AST::Syntax>&,
        size_t, const std::function<AST::Expr(size_t)>&)> infer;
    std::function<AST::Expr(const AST::Registry&, AST::Expr, AST::TypeExpr, TypeSystem::InstanceKey&)> value;
};
}
