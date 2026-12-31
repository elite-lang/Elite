#pragma once
#include "Statement.h"

namespace Elite {
namespace IR {

class IRBuilder;
enum class Effects { Unknown, Pure, Reads, Writes };

struct OperationDescriptor final : IRNode {
    using Verify = bool (*)(const Type&, const Values&);
    using Lower = const Expr& (*)(IRBuilder&, const Expr&);
    const std::string qualifiedName;
    const Verify verify;
    const Effects effects;
    const Lower lower;

    OperationDescriptor(IRContext& c, Origin o, std::string name, Verify check,
                        Effects e = Effects::Unknown, Lower fn = nullptr)
        : IRNode(c, std::move(o)), qualifiedName(std::move(name)), verify(check),
          effects(e), lower(fn) {
        if (!check || qualifiedName.empty()) throw std::invalid_argument("Invalid operation");
    }
};

struct ExtensionExpr final : ValueExpr {
    const OperationDescriptor& operation;
    const Values operands;
    ExtensionExpr(IRContext& c, Origin o, const Type& t, const OperationDescriptor& op, Values args)
        : ValueExpr(c, std::move(o), t), operation(op), operands(std::move(args)) {
        c.check(op);
        for (auto v : operands) {
            if (!v) throw std::invalid_argument("Null operand");
            c.check(*v);
        }
        if (!op.verify(t, operands)) throw std::invalid_argument(op.qualifiedName);
    }
};

struct ExtensionStmt final : Stmt {
    const ExtensionExpr& operation;
    ExtensionStmt(IRContext& c, Origin o, const ExtensionExpr& op)
        : Stmt(c, std::move(o)), operation(op) { c.check(op); }
};

}
}
