#include "Expand.h"

namespace Elite::Result {
namespace {
using namespace AST;

struct Expansion {
    const Registry& r;
    unsigned serial = 0;

    template<class T>
    T located(T syntax, SourceRange site) const {
        Fields fields;
        for (auto& field : syntax.node()->schema().fields)
            fields.push_back(syntax.node()->get(field.name));
        return T(r.make(T::kindName(), std::move(fields), site));
    }

    NodeRef rewrite(NodeRef node, std::string result = {}) {
        Syntax s(node);
        if (s.is<FunctionDecl>()) {
            auto type = s.as<FunctionDecl>().result();
            result = type.is<NamedType>() ? type.as<NamedType>().name() : "";
        }
        if (s.is<Block>()) {
            std::vector<Stmt> out;
            for (auto stmt : s.as<Block>().statements()) {
                if (stmt.is<VarDecl>()) {
                    auto local = stmt.as<VarDecl>();
                    auto init = local.initializer();
                    if (init && init.value().is<PostfixExpr>() && init.value().as<PostfixExpr>().op() == "?") {
                        if (result.empty()) throw std::invalid_argument("? requires a named Result return type");
                        auto operand = init.value().as<PostfixExpr>().operand();
                        // '$' is reserved to generated identifiers. Keep the source
                        // binding in its original scope and evaluate the operand once.
                        auto site = operand.node()->source;
                        auto tmp = located(Identifier(r, "$try" + std::to_string(serial++)), site);
                        auto call = [&](std::string name, Expr arg) {
                            return located(CallExpr(r, located(Identifier(r, name), site), {arg}), site);
                        };
                        out.push_back(VarDecl(r, tmp, {}, Expr(rewrite(operand.node(), result))));
                        auto error = call("err" + result, call("$resultError", tmp));
                        out.push_back(IfStmt(r, call("$failed", tmp), Block(r, {ReturnStmt(r, error)}), {}));
                        out.push_back(local.withInitializer(r, call("$resultValue", tmp)));
                        continue;
                    }
                }
                out.emplace_back(rewrite(stmt.node(), result));
            }
            return s.as<Block>().withStatements(r, out).node();
        }
        if (s.is<PostfixExpr>() && s.as<PostfixExpr>().op() == "?")
            throw std::invalid_argument("? requires a let initializer inside a block");
        for (auto& field : node->schema().fields) {
            if (field.type != Type::Child) continue;
            auto values = node->get(field.name);
            bool changed = false;
            for (auto& item : values) {
                auto next = rewrite(item.asChild(), result);
                if (next != item.asChild()) { item = Value(next); changed = true; }
            }
            if (changed) node = r.replace(*node, field.name, std::move(values));
        }
        return node;
    }
};
}
AST::NodeRef expand(const AST::Registry& r, AST::Program program) {
    return Expansion{r}.rewrite(program.node());
}
}
