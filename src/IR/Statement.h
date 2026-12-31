#pragma once
#include "Expr.h"

namespace Elite {
namespace IR {

struct Stmt : IRNode { using IRNode::IRNode; };
using Statements = std::vector<const Stmt*>;

struct CleanupStmt final : Stmt {
    const LabelSymbol& region;
    const Stmt& action;
    CleanupStmt(IRContext& c, Origin o, const LabelSymbol& r, const Stmt& a)
        : Stmt(c, std::move(o)), region(r), action(a) { c.check(r); c.check(a); }
};

// Execution order on this edge only. An explicit jump skips block fallthrough.
using Cleanups = std::vector<const CleanupStmt*>;

struct BlockStmt final : Stmt {
    const Statements statements;
    const Cleanups onFallthrough;
    BlockStmt(IRContext& c, Origin o, Statements items, Cleanups actions = {})
        : Stmt(c, std::move(o)), statements(std::move(items)), onFallthrough(std::move(actions)) {
        for (auto s : statements) {
            if (!s) throw std::invalid_argument("Null statement");
            c.check(*s);
        }
    }
};

struct FreeStmt final : Stmt {
    const ValueExpr& target;
    FreeStmt(IRContext& c, Origin o, const ValueExpr& target)
        : Stmt(c, std::move(o)), target(target) { c.check(target); }
};

struct ExprStmt final : Stmt {
    const Expr& expression;
    ExprStmt(IRContext& c, Origin o, const Expr& e)
        : Stmt(c, std::move(o)), expression(e) { c.check(e); }
};

struct VariableDeclStmt final : Stmt {
    const LocalSymbol& variable;
    const ValueExpr* const initializer;
    VariableDeclStmt(IRContext& c, Origin o, const LocalSymbol& v, const ValueExpr* init)
        : Stmt(c, std::move(o)), variable(v), initializer(init) {
        c.check(v);
        if (init && &init->type != &v.type) throw std::invalid_argument("Initializer mismatch");
    }
};

struct IfStmt final : Stmt {
    const ValueExpr& condition;
    const Stmt& thenBranch;
    const Stmt* const elseBranch;
    IfStmt(IRContext& c, Origin o, const ValueExpr& cond, const Stmt& a, const Stmt* b = nullptr)
        : Stmt(c, std::move(o)), condition(cond), thenBranch(a), elseBranch(b) {
        c.check(cond);
        c.check(a);
        if (b) c.check(*b);
        if (cond.type.kind != TypeKind::Bool) throw std::invalid_argument("Expected Bool");
    }
};

// Allocate the label before building the body so jumps have stable resolved targets.
struct LoopStmt : Stmt {
    const LabelSymbol& label;
    const Stmt& body;
    LoopStmt(IRContext& c, Origin o, const LabelSymbol& l, const Stmt& b)
        : Stmt(c, std::move(o)), label(l), body(b) { c.check(l); c.check(b); }
};
struct WhileStmt : LoopStmt {
    const ValueExpr& condition;
    enum class Test { While, DoWhile, DoUntil };
    const Test test;
    WhileStmt(IRContext& c, Origin o, const LabelSymbol& l, const ValueExpr& cond, const Stmt& b,
              Test mode = Test::While)
        : LoopStmt(c, std::move(o), l, b), condition(cond), test(mode) {
        c.check(cond);
        if (cond.type.kind != TypeKind::Bool) throw std::invalid_argument("Expected Bool");
    }
};
struct ForStmt final : WhileStmt {
    const Stmt& init;
    const Expr& step;
    ForStmt(IRContext& c, Origin o, const LabelSymbol& l, const Stmt& i,
            const ValueExpr& cond, const Expr& next, const Stmt& b)
        : WhileStmt(c, std::move(o), l, cond, b), init(i), step(next) {
        c.check(i);
        c.check(next);
    }
};

struct JumpStmt : Stmt {
    const LabelSymbol& target;
    const Cleanups onExit;
    JumpStmt(IRContext& c, Origin o, const LabelSymbol& l, Cleanups actions = {})
        : Stmt(c, std::move(o)), target(l), onExit(std::move(actions)) { c.check(l); }
};
struct BreakStmt final : JumpStmt { using JumpStmt::JumpStmt; };
struct ContinueStmt final : JumpStmt { using JumpStmt::JumpStmt; };

struct ReturnStmt final : Stmt {
    const FunctionSymbol& target;
    const ValueExpr* const result;
    const Cleanups onExit; // Evaluate the result before executing these actions.
    ReturnStmt(IRContext& c, Origin o, const FunctionSymbol& f, const ValueExpr* v = nullptr,
               Cleanups actions = {})
        : Stmt(c, std::move(o)), target(f), result(v), onExit(std::move(actions)) {
        c.check(f);
        if (f.signature.result.kind == TypeKind::Void ? v != nullptr :
            !v || &v->type != &f.signature.result)
            throw std::invalid_argument("Return type mismatch");
    }
};

struct Case {
    const ValueExpr* pattern; // null for the default arm
    const Stmt& body;
};
struct SwitchStmt : Stmt {
    const ValueExpr& subject;
    const std::vector<Case> cases;
    SwitchStmt(IRContext& c, Origin o, const ValueExpr& v, std::vector<Case> arms)
        : Stmt(c, std::move(o)), subject(v), cases(std::move(arms)) {
        c.check(v);
        for (const auto& arm : cases) {
            if (arm.pattern) c.check(*arm.pattern);
            c.check(arm.body);
        }
    }
};
struct MatchStmt final : SwitchStmt { using SwitchStmt::SwitchStmt; };
struct ThrowStmt final : Stmt {
    const ValueExpr& error;
    ThrowStmt(IRContext& c, Origin o, const ValueExpr& e)
        : Stmt(c, std::move(o)), error(e) { c.check(e); }
};
struct TryStmt final : Stmt {
    const BlockStmt& body;
    const BlockStmt& handler;
    TryStmt(IRContext& c, Origin o, const BlockStmt& b, const BlockStmt& h)
        : Stmt(c, std::move(o)), body(b), handler(h) { c.check(b); c.check(h); }
};

}
}
